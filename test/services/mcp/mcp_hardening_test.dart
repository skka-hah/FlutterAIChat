@Tags(['unit'])
library;

import 'dart:async';
import 'dart:convert';

import 'package:ai_chat/models/mcp/remote_mcp_server.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/mcp/deep_wiki_mcp_client.dart';
import 'package:ai_chat/services/mcp/remote_mcp_client.dart';
import 'package:ai_chat/services/mcp/remote_mcp_manager.dart';
import 'package:ai_chat/tools/handlers/remote_mcp_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('RemoteMcpClient & DeepWikiMcpClient hardening', () {
    test(
        'RemoteMcpClient sends best-effort DELETE on teardown and flushes SSE at EOF with keepalives',
        () async {
      final deletedSessions = <String?>[];
      final client = RemoteMcpClient(
        endpoint: Uri.parse('https://mcp.example.com/mcp'),
        client: MockClient.streaming((request, body) async {
          if (request.method == 'DELETE') {
            deletedSessions.add(request.headers['Mcp-Session-Id']);
            return http.StreamedResponse(const Stream.empty(), 204);
          }
          final payload =
              jsonDecode(await body.bytesToString()) as Map<String, dynamic>;
          final method = payload['method'] as String;
          if (method == 'initialize') {
            return http.StreamedResponse(
              Stream.value(utf8.encode(jsonEncode({
                'jsonrpc': '2.0',
                'id': payload['id'],
                'result': {
                  'protocolVersion': '2025-03-26',
                  'capabilities': {'tools': const <String, Object?>{}},
                },
              }))),
              200,
              headers: const {
                'content-type': 'application/json',
                'mcp-session-id': 'sess-del-1',
              },
            );
          }
          if (method == 'notifications/initialized') {
            return http.StreamedResponse(const Stream.empty(), 202);
          }
          // SSE stream with comment keepalive, server-initiated ping request,
          // and final response WITHOUT a trailing blank line before EOF.
          final sse = [
            ': keepalive',
            'event: ping',
            'data: {}',
            '',
            'event: message',
            'data: ${jsonEncode({'jsonrpc': '2.0', 'id': 99, 'method': 'ping'})}',
            '',
            'event: message',
            'data: ${jsonEncode({
              'jsonrpc': '2.0',
              'id': payload['id'],
              'result': {
                'content': [
                  {'type': 'text', 'text': 'eof-flushed'},
                ],
              },
            })}',
          ].join('\n');
          return http.StreamedResponse(
            Stream.value(utf8.encode(sse)),
            200,
            headers: const {'content-type': 'text/event-stream'},
          );
        }),
      );
      addTearDown(client.close);

      final outcome = await client.callTool(
        toolName: 'demo',
        arguments: const {},
        active: () async => true,
      );

      expect(outcome.content, 'eof-flushed');
      expect(deletedSessions, ['sess-del-1']);
    });

    test('DeepWikiMcpClient sends best-effort DELETE on verify teardown',
        () async {
      final deletedSessions = <String?>[];
      final client = DeepWikiMcpClient(
        client: MockClient.streaming((request, body) async {
          if (request.method == 'DELETE') {
            deletedSessions.add(request.headers['Mcp-Session-Id']);
            return http.StreamedResponse(const Stream.empty(), 204);
          }
          final payload =
              jsonDecode(await body.bytesToString()) as Map<String, dynamic>;
          final method = payload['method'] as String;
          if (method == 'initialize') {
            return http.StreamedResponse(
              Stream.value(utf8.encode(jsonEncode({
                'jsonrpc': '2.0',
                'id': payload['id'],
                'result': {
                  'protocolVersion': '2025-03-26',
                  'capabilities': {'tools': const <String, Object?>{}},
                },
              }))),
              200,
              headers: const {
                'content-type': 'application/json',
                'mcp-session-id': 'dw-sess-1',
              },
            );
          }
          if (method == 'notifications/initialized') {
            return http.StreamedResponse(const Stream.empty(), 202);
          }
          return http.StreamedResponse(
            Stream.value(utf8.encode(jsonEncode({
              'jsonrpc': '2.0',
              'id': payload['id'],
              'result': {
                'tools': [
                  {
                    'name': 'read_wiki_structure',
                    'inputSchema': {
                      'type': 'object',
                      'additionalProperties': false,
                      'required': ['repoName'],
                      'properties': {
                        'repoName': {'type': 'string'},
                      },
                    },
                  },
                ],
              },
            }))),
            200,
            headers: const {'content-type': 'application/json'},
          );
        }),
      );
      addTearDown(client.close);

      await client.verify(active: () async => true);
      expect(deletedSessions, ['dw-sess-1']);
    });
  });

  group('RemoteMcpManager & RemoteMcpToolHandler hardening', () {
    test(
        'setToolEnabled(false) aborts only the disabled tool without aborting sibling tools',
        () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final settings =
          AppSettingsRepository(prefs, localDefaultsLoader: () async => null);
      final toolAStarted = Completer<void>();
      final toolBStarted = Completer<void>();
      final releaseToolB = Completer<void>();
      final releaseToolA = Completer<void>();

      http.Client buildMockHttp() => MockClient.streaming((request, body) async {
            if (request.method == 'DELETE') {
              return http.StreamedResponse(const Stream.empty(), 204);
            }
            final payload =
                jsonDecode(await body.bytesToString()) as Map<String, dynamic>;
            final method = payload['method'] as String;
            if (method == 'initialize') {
              return http.StreamedResponse(
                Stream.value(utf8.encode(jsonEncode({
                  'jsonrpc': '2.0',
                  'id': payload['id'],
                  'result': {
                    'protocolVersion': '2025-03-26',
                    'capabilities': {'tools': const <String, Object?>{}},
                  },
                }))),
                200,
                headers: const {'content-type': 'application/json'},
              );
            }
            if (method == 'notifications/initialized') {
              return http.StreamedResponse(const Stream.empty(), 202);
            }
            if (method == 'tools/list') {
              return http.StreamedResponse(
                Stream.value(utf8.encode(jsonEncode({
                  'jsonrpc': '2.0',
                  'id': payload['id'],
                  'result': {
                    'tools': [
                      {
                        'name': 'tool_a',
                        'inputSchema': {'type': 'object'},
                        'annotations': {'readOnlyHint': true},
                      },
                      {
                        'name': 'tool_b',
                        'inputSchema': {'type': 'object'},
                        'annotations': {'readOnlyHint': true},
                      },
                    ],
                  },
                }))),
                200,
                headers: const {'content-type': 'application/json'},
              );
            }
            final name = (payload['params'] as Map)['name'];
            if (name == 'tool_a') {
              if (!toolAStarted.isCompleted) toolAStarted.complete();
              await releaseToolA.future;
            } else if (name == 'tool_b') {
              if (!toolBStarted.isCompleted) toolBStarted.complete();
              await releaseToolB.future;
            }
            return http.StreamedResponse(
              Stream.value(utf8.encode(jsonEncode({
                'jsonrpc': '2.0',
                'id': payload['id'],
                'result': {
                  'content': [
                    {'type': 'text', 'text': 'done:$name'},
                  ],
                },
              }))),
              200,
              headers: const {'content-type': 'application/json'},
            );
          });

      final manager = RemoteMcpManager(
        settings: settings,
        createClient: ({required endpoint, required authHeaders}) =>
            RemoteMcpClient(
          endpoint: endpoint,
          authHeaders: authHeaders,
          client: buildMockHttp(),
        ),
      );
      addTearDown(() {
        if (!releaseToolA.isCompleted) releaseToolA.complete();
        if (!releaseToolB.isCompleted) releaseToolB.complete();
        manager.dispose();
      });

      final server = await manager.saveAndConnectServer(
        name: 'MultiTool',
        endpointUrl: 'https://mcp.example.com/mcp',
        authMode: RemoteMcpAuthMode.none,
      );
      final gen = manager.generationFor(server.id);
      final ownerCancel = Completer<void>();

      final callA = manager.callTool(
        serverId: server.id,
        remoteToolName: 'tool_a',
        arguments: const {},
        expectedRevision: server.connectionRevision!,
        expectedGeneration: gen,
        ownerCancellation: ownerCancel.future,
      );
      final callB = manager.callTool(
        serverId: server.id,
        remoteToolName: 'tool_b',
        arguments: const {},
        expectedRevision: server.connectionRevision!,
        expectedGeneration: gen,
        ownerCancellation: ownerCancel.future,
      );

      await Future.wait([toolAStarted.future, toolBStarted.future]);
      final callAExpectation = expectLater(
        callA,
        throwsA(isA<RemoteMcpException>()
            .having((e) => e.code, 'code', 'mcp_revoked')),
      );
      await manager.setToolEnabled(server.id, 'tool_a', false);
      await callAExpectation;

      releaseToolB.complete();
      final outcomeB = await callB;
      expect(outcomeB.content, 'done:tool_b');
    });

    test('RemoteMcpToolHandler allows null for nullable required fields',
        () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final settings =
          AppSettingsRepository(prefs, localDefaultsLoader: () async => null);
      final manager = RemoteMcpManager(settings: settings);
      addTearDown(manager.dispose);

      const server = RemoteMcpServerConfig(
        id: 'mcp_1',
        name: 'NullableServer',
        endpointUrl: 'https://mcp.example.com/mcp',
        connected: true,
        connectionRevision: 'rev1',
      );
      const descriptor = RemoteMcpToolDescriptor(
        name: 'query_items',
        inputSchema: {
          'type': 'object',
          'required': ['cursor', 'filter', 'tag', 'requiredNonNull'],
          'properties': {
            'cursor': {
              'type': ['string', 'null'],
            },
            'filter': {
              'type': 'string',
              'nullable': true,
            },
            'tag': {
              'anyOf': [
                {'type': 'string'},
                {'type': 'null'},
              ],
            },
            'requiredNonNull': {'type': 'string'},
          },
        },
      );
      final handler = RemoteMcpToolHandler(
        manager: manager,
        server: server,
        descriptor: descriptor,
        runtimeToolName: 'mcp_query_items',
        boundRevision: 'rev1',
        boundGeneration: 0,
      );

      final valid = await handler.normalizeArguments(
        rawArguments: {
          'cursor': null,
          'filter': null,
          'tag': null,
          'requiredNonNull': 'active',
        },
        userMessage: 'list',
        history: const [],
        now: DateTime(2026),
      );
      expect(valid.isValid, isTrue);

      final invalid = await handler.normalizeArguments(
        rawArguments: {
          'cursor': null,
          'filter': null,
          'tag': null,
          'requiredNonNull': null,
        },
        userMessage: 'list',
        history: const [],
        now: DateTime(2026),
      );
      expect(invalid.isValid, isFalse);
      expect(invalid.errorCode, 'mcp_missing_argument');
    });
  });
}
