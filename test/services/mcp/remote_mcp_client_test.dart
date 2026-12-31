import 'dart:async';
import 'dart:convert';

import 'package:ai_chat/models/mcp/remote_mcp_server.dart';
import 'package:ai_chat/services/mcp/remote_mcp_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('RemoteMcpServerConfig validation and naming', () {
    test('accepts https and loopback http endpoints and rejects unsafe URLs',
        () {
      expect(
        RemoteMcpServerConfig.validateEndpointUrl('https://mcp.example.com/v1'),
        isNull,
      );
      expect(
        RemoteMcpServerConfig.validateEndpointUrl('http://localhost:3000/mcp'),
        isNull,
      );
      expect(
        RemoteMcpServerConfig.validateEndpointUrl('http://127.0.0.1:8080/mcp'),
        isNull,
      );
      expect(
        RemoteMcpServerConfig.validateEndpointUrl('http://mcp.example.com/mcp'),
        isNotNull,
      );
      expect(
        RemoteMcpServerConfig.validateEndpointUrl(
            'https://user:pass@mcp.example.com/mcp'),
        isNotNull,
      );
      expect(
        RemoteMcpServerConfig.validateEndpointUrl('https://mcp.example.com#x'),
        isNotNull,
      );
    });

    test('validates custom auth header names and hides secrets in summaries',
        () {
      expect(RemoteMcpServerConfig.validateAuthHeaderName('X-API-Key'), isNull);
      expect(
          RemoteMcpServerConfig.validateAuthHeaderName('Mcp-Session-Id'),
          isNotNull);
      expect(
          RemoteMcpServerConfig.validateAuthHeaderName('Bad Header'), isNotNull);

      const server = RemoteMcpServerConfig(
        id: 'mcp_1',
        name: 'GitHub Tools',
        endpointUrl: 'https://api.example.com/secret-path?token=123',
        authMode: RemoteMcpAuthMode.bearer,
        authSecret: 'super-secret-value',
        connected: true,
        connectionRevision: 'rev1',
      );
      expect(server.originPreview, 'https://api.example.com');
      expect(server.toString(), isNot(contains('super-secret-value')));
      expect(server.toString(), isNot(contains('secret-path')));
      expect(server.buildAuthHeaders(),
          {'Authorization': 'Bearer super-secret-value'});
    });

    test('generates provider-safe, collision-free runtime tool names', () {
      const serverA = RemoteMcpServerConfig(
        id: 'mcp_a',
        name: 'My Server!',
        endpointUrl: 'https://a.example.com/mcp',
      );
      const serverB = RemoteMcpServerConfig(
        id: 'mcp_b',
        name: 'My Server!',
        endpointUrl: 'https://b.example.com/mcp',
      );
      final nameA = serverA.runtimeToolNameFor(
          'very_long_remote_tool_name_with_extra_characters_beyond_limit');
      final nameB = serverB.runtimeToolNameFor(
          'very_long_remote_tool_name_with_extra_characters_beyond_limit');
      expect(nameA, isNot(equals(nameB)));
      expect(nameA.length, lessThanOrEqualTo(64));
      expect(RegExp(r'^[a-z0-9_-]{1,64}$').hasMatch(nameA), isTrue);
    });
  });

  group('RemoteMcpClient', () {
    test('discovers paginated tools with annotations and sends auth headers',
        () async {
      final server = _MockMcpServer(
        toolPages: [
          (
            tools: [
              {
                'name': 'search_docs',
                'title': 'Search Docs',
                'description': 'Search indexed documents.',
                'inputSchema': {
                  r'$schema': 'https://json-schema.org/draft/2020-12/schema',
                  'type': 'object',
                  'properties': {
                    'query': {'type': 'string', 'description': 'Search terms'},
                  },
                  'required': ['query'],
                },
                'annotations': {'readOnlyHint': true},
              },
            ],
            nextCursor: 'page-2',
          ),
          (
            tools: [
              {
                'name': 'delete_record',
                'description': 'Deletes a remote record.',
                'inputSchema': {
                  'type': 'object',
                  'properties': {
                    'id': {'type': 'string'},
                  },
                  'required': ['id'],
                },
                'annotations': {
                  'readOnlyHint': false,
                  'destructiveHint': true,
                },
              },
            ],
            nextCursor: null,
          ),
        ],
      );
      final client = RemoteMcpClient(
        endpoint: Uri.parse('https://mcp.example.com/mcp'),
        authHeaders: const {'Authorization': 'Bearer tok_123'},
        client: server.client,
      );
      addTearDown(client.close);

      final tools = await client.discoverTools(active: () async => true);

      expect(server.methods, [
        'initialize',
        'notifications/initialized',
        'tools/list',
        'tools/list',
      ]);
      expect(server.lastHeaders['authorization'], 'Bearer tok_123');
      expect(server.lastHeaders['mcp-session-id'], 'sess-1');
      expect(tools, hasLength(2));
      expect(tools[0].name, 'search_docs');
      expect(tools[0].isReadOnly, isTrue);
      expect(tools[0].isDestructive, isFalse);
      expect(tools[0].inputSchema, isNot(contains(r'$schema')));
      expect(tools[1].name, 'delete_record');
      expect(tools[1].isReadOnly, isFalse);
      expect(tools[1].isDestructive, isTrue);
    });

    test('handles SSE responses and skips progress notifications', () async {
      final server = _MockMcpServer(
        onToolCall: (id, params) async {
          final controller = StreamController<List<int>>();
          scheduleMicrotask(() {
            controller.add(utf8.encode(
              'event: message\ndata: ${jsonEncode({
                'jsonrpc': '2.0',
                'method': 'notifications/progress',
                'params': {'progress': 1},
              })}\n\n',
            ));
            controller.add(utf8.encode(
              'event: message\ndata: ${jsonEncode({
                'jsonrpc': '2.0',
                'id': id,
                'result': {
                  'content': [
                    {'type': 'text', 'text': 'Line 1'},
                    {
                      'type': 'resource',
                      'resource': {
                        'uri': 'memo://note',
                        'text': 'Embedded text',
                      },
                    },
                    {'type': 'image', 'mimeType': 'image/png'},
                  ],
                },
              })}\n\n',
            ));
            unawaited(controller.close());
          });
          return http.StreamedResponse(
            controller.stream,
            200,
            headers: const {'content-type': 'text/event-stream'},
          );
        },
      );
      final client = RemoteMcpClient(
        endpoint: Uri.parse('https://mcp.example.com/mcp'),
        client: server.client,
      );
      addTearDown(client.close);

      final outcome = await client.callTool(
        toolName: 'search_docs',
        arguments: const {'query': 'mcp'},
        active: () async => true,
      );

      expect(outcome.isError, isFalse);
      expect(outcome.content, contains('Line 1'));
      expect(outcome.content, contains('Resource (memo://note):'));
      expect(outcome.content, contains('[Binary image content omitted: image/png]'));
    });

    test('maps HTTP 401 to mcp_auth_failed without leaking credentials',
        () async {
      final client = RemoteMcpClient(
        endpoint: Uri.parse('https://mcp.example.com/mcp'),
        authHeaders: const {'Authorization': 'Bearer secret-token-xyz'},
        client: MockClient.streaming((_, __) async =>
            http.StreamedResponse(const Stream.empty(), 401)),
      );
      addTearDown(client.close);

      await expectLater(
        client.discoverTools(active: () async => true),
        throwsA(
          isA<RemoteMcpException>()
              .having((e) => e.code, 'code', 'mcp_auth_failed')
              .having((e) => e.message, 'message',
                  isNot(contains('secret-token-xyz'))),
        ),
      );
    });

    test('returns isError=true outcome when remote tool reports tool error',
        () async {
      final server = _MockMcpServer(
        onToolCall: (id, params) async => http.StreamedResponse(
          Stream.value(utf8.encode(jsonEncode({
            'jsonrpc': '2.0',
            'id': id,
            'result': {
              'isError': true,
              'content': [
                {'type': 'text', 'text': 'Repository not found'},
              ],
            },
          }))),
          200,
          headers: const {'content-type': 'application/json'},
        ),
      );
      final client = RemoteMcpClient(
        endpoint: Uri.parse('https://mcp.example.com/mcp'),
        client: server.client,
      );
      addTearDown(client.close);

      final outcome = await client.callTool(
        toolName: 'search_docs',
        arguments: const {'query': 'missing'},
        active: () async => true,
      );

      expect(outcome.isError, isTrue);
      expect(outcome.content, 'Repository not found');
    });
  });
}

class _MockMcpServer {
  _MockMcpServer({
    this.toolPages = const [],
    this.onToolCall,
  });

  final List<({List<Map<String, Object?>> tools, String? nextCursor})> toolPages;
  final Future<http.StreamedResponse> Function(
      int id, Map<String, dynamic> params)? onToolCall;

  final methods = <String>[];
  Map<String, String> lastHeaders = const {};
  var _pageIndex = 0;

  late final http.Client client = MockClient.streaming((request, body) async {
    final text = await body.bytesToString();
    final payload = jsonDecode(text) as Map<String, dynamic>;
    final method = payload['method'] as String;
    methods.add(method);
    lastHeaders = {
      for (final entry in request.headers.entries)
        entry.key.toLowerCase(): entry.value,
    };
    if (method == 'notifications/initialized') {
      return http.StreamedResponse(const Stream.empty(), 202);
    }
    final id = payload['id'] as int;
    if (method == 'initialize') {
      return _jsonResponse(
        {
          'jsonrpc': '2.0',
          'id': id,
          'result': {
            'protocolVersion': '2025-03-26',
            'capabilities': {'tools': <String, Object?>{}},
          },
        },
        headers: const {'mcp-session-id': 'sess-1'},
      );
    }
    if (method == 'tools/list') {
      final page = _pageIndex < toolPages.length
          ? toolPages[_pageIndex++]
          : (tools: const <Map<String, Object?>>[], nextCursor: null);
      return _jsonResponse({
        'jsonrpc': '2.0',
        'id': id,
        'result': {
          'tools': page.tools,
          if (page.nextCursor != null) 'nextCursor': page.nextCursor,
        },
      });
    }
    if (method == 'tools/call' && onToolCall != null) {
      return onToolCall!(
        id,
        Map<String, dynamic>.from(payload['params'] as Map),
      );
    }
    return _jsonResponse({
      'jsonrpc': '2.0',
      'id': id,
      'result': {
        'content': [
          {'type': 'text', 'text': 'ok'},
        ],
      },
    });
  });

  http.StreamedResponse _jsonResponse(
    Map<String, Object?> body, {
    Map<String, String> headers = const {},
  }) =>
      http.StreamedResponse(
        Stream.value(utf8.encode(jsonEncode(body))),
        200,
        headers: {
          'content-type': 'application/json',
          ...headers,
        },
      );
}
