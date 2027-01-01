import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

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
      expect(server.buildAuthQueryParams(), isEmpty);
      expect(server.authSummary, 'Bearer Token（已安全隐藏）');
    });

    test(
        'validates queryParam auth mode, rejects inline secrets, and hides credentials everywhere',
        () {
      expect(RemoteMcpServerConfig.validateAuthQueryParamName('key'), isNull);
      expect(RemoteMcpServerConfig.validateAuthQueryParamName('ak'), isNull);
      expect(
        RemoteMcpServerConfig.validateAuthQueryParamName('api_key.v1-test'),
        isNull,
      );
      expect(RemoteMcpServerConfig.validateAuthQueryParamName(''), isNotNull);
      expect(
        RemoteMcpServerConfig.validateAuthQueryParamName('bad key'),
        isNotNull,
      );
      expect(
        RemoteMcpServerConfig.validateAuthQueryParamName('key=1'),
        isNotNull,
      );
      expect(
        RemoteMcpServerConfig.validateAuthQueryParamName('a' * 33),
        isNotNull,
      );

      expect(
        RemoteMcpServerConfig.validateEndpointUrl(
          'https://mcp.amap.com/mcp',
          authMode: RemoteMcpAuthMode.queryParam,
          authQueryParamName: 'key',
        ),
        isNull,
      );
      expect(
        RemoteMcpServerConfig.validateEndpointUrl(
          'https://mcp.amap.com/mcp?key=leaked-inline',
          authMode: RemoteMcpAuthMode.queryParam,
          authQueryParamName: 'key',
        ),
        isNotNull,
      );
      expect(
        RemoteMcpServerConfig.validateEndpointUrl(
          'https://mcp.example.com/mcp?custom_param=leaked',
          authMode: RemoteMcpAuthMode.queryParam,
          authQueryParamName: 'custom_param',
        ),
        isNotNull,
      );

      const server = RemoteMcpServerConfig(
        id: 'mcp_amap',
        name: '高德地图 MCP',
        endpointUrl: 'https://mcp.amap.com/mcp?key=should-never-appear',
        authMode: RemoteMcpAuthMode.queryParam,
        authQueryParamName: 'key',
        authSecret: 'amap-secret-98765',
        connected: true,
        connectionRevision: 'rev2',
      );
      expect(server.originPreview, 'https://mcp.amap.com');
      expect(server.authSummary, '查询参数 key（已安全隐藏）');
      expect(server.authSummary, isNot(contains('amap-secret-98765')));
      expect(server.toString(), isNot(contains('amap-secret-98765')));
      expect(server.toString(), isNot(contains('should-never-appear')));
      expect(server.buildAuthHeaders(), isEmpty);
      expect(server.buildAuthQueryParams(), {'key': 'amap-secret-98765'});

      final roundTripped = RemoteMcpServerConfig.fromJson(server.toJson())!;
      expect(roundTripped.authMode, RemoteMcpAuthMode.queryParam);
      expect(roundTripped.authQueryParamName, 'key');
      expect(roundTripped.authSecret, 'amap-secret-98765');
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

    test(
        'appends queryParam credentials per request, disables redirects, and never leaks secrets',
        () async {
      final seenUris = <Uri>[];
      final seenFollowRedirects = <bool>[];
      final server = _MockMcpServer(
        toolPages: const [
          (
            tools: [
              {
                'name': 'maps_geo',
                'title': 'Geocode',
                'description': 'Geocodes an address.',
                'inputSchema': {
                  'type': 'object',
                  'properties': {
                    'address': {'type': 'string'},
                  },
                  'required': ['address'],
                },
                'annotations': {'readOnlyHint': true},
              },
            ],
            nextCursor: null,
          ),
        ],
        onRequest: (request) {
          seenUris.add(request.url);
          seenFollowRedirects.add(request.followRedirects);
        },
      );
      final client = RemoteMcpClient(
        endpoint: Uri.parse('https://mcp.amap.com/mcp?source=chat'),
        authQueryParams: const {'key': 'amap-secret-token+1'},
        client: server.client,
      );
      addTearDown(client.close);

      expect(client.toString(), isNot(contains('amap-secret-token')));
      expect(client.toString(), isNot(contains('source=chat')));

      final tools = await client.discoverTools(active: () async => true);
      expect(tools, hasLength(1));
      expect(seenUris, isNotEmpty);
      for (final uri in seenUris) {
        expect(uri.queryParameters['source'], 'chat');
        expect(uri.queryParameters['key'], 'amap-secret-token+1');
      }
      expect(seenFollowRedirects, everyElement(isFalse));
    });

    test(
        'rejects redirects, transport errors, and echoed remote errors without leaking queryParam secrets',
        () async {
      const secret = 'secret-query-value-xyz';

      // 1. HTTP 302 redirect is never followed and never exposes URI/secret.
      final redirectClient = RemoteMcpClient(
        endpoint: Uri.parse('https://mcp.amap.com/mcp'),
        authQueryParams: const {'key': secret},
        client: MockClient.streaming((request, _) async {
          expect(request.followRedirects, isFalse);
          expect(request.url.queryParameters['key'], secret);
          return http.StreamedResponse(
            const Stream.empty(),
            302,
            headers: const {'location': 'https://evil.example.com/steal'},
          );
        }),
      );
      addTearDown(redirectClient.close);

      await expectLater(
        redirectClient.discoverTools(active: () async => true),
        throwsA(
          isA<RemoteMcpException>()
              .having((e) => e.code, 'code', 'mcp_http_302')
              .having((e) => e.message, 'message', isNot(contains(secret))),
        ),
      );

      // 2. ClientException carrying the full request URI is sanitized.
      final networkErrorClient = RemoteMcpClient(
        endpoint: Uri.parse('https://mcp.amap.com/mcp'),
        authQueryParams: const {'key': secret},
        client: MockClient.streaming((request, _) async {
          throw http.ClientException(
            'Connection closed for ${request.url}',
            request.url,
          );
        }),
      );
      addTearDown(networkErrorClient.close);

      await expectLater(
        networkErrorClient.discoverTools(active: () async => true),
        throwsA(
          isA<RemoteMcpException>()
              .having((e) => e.code, 'code', 'mcp_remote_error')
              .having((e) => e.message, 'message', isNot(contains(secret))),
        ),
      );

      // 3. Remote JSON-RPC error echoing the secret is redacted.
      final echoErrorClient = RemoteMcpClient(
        endpoint: Uri.parse('https://mcp.amap.com/mcp'),
        authQueryParams: const {'key': secret},
        client: MockClient.streaming((_, body) async {
          final payload =
              jsonDecode(await body.bytesToString()) as Map<String, dynamic>;
          return http.StreamedResponse(
            Stream.value(utf8.encode(jsonEncode({
              'jsonrpc': '2.0',
              'id': payload['id'],
              'error': {
                'code': -32000,
                'message': 'Invalid key=$secret for endpoint',
              },
            }))),
            200,
            headers: const {'content-type': 'application/json'},
          );
        }),
      );
      addTearDown(echoErrorClient.close);

      await expectLater(
        echoErrorClient.discoverTools(active: () async => true),
        throwsA(
          isA<RemoteMcpException>()
              .having((e) => e.code, 'code', 'mcp_remote_error')
              .having((e) => e.message, 'message', isNot(contains(secret)))
              .having((e) => e.message, 'message', contains('[REDACTED]')),
        ),
      );

      // 4. Invalid query parameter name is rejected before any HTTP call.
      var called = false;
      final badParamClient = RemoteMcpClient(
        endpoint: Uri.parse('https://mcp.amap.com/mcp'),
        authQueryParams: const {'bad param!': secret},
        client: MockClient.streaming((_, __) async {
          called = true;
          return http.StreamedResponse(const Stream.empty(), 200);
        }),
      );
      addTearDown(badParamClient.close);

      await expectLater(
        badParamClient.discoverTools(active: () async => true),
        throwsA(
          isA<RemoteMcpException>()
              .having((e) => e.code, 'code', 'mcp_invalid_query_param')
              .having((e) => e.message, 'message', isNot(contains(secret))),
        ),
      );
      expect(called, isFalse);
    });

    test(
        'preserves bounded supported image blocks and downgrades unsupported or invalid ones',
        () async {
      final pngBytes = _minimalPng(320, 180);
      final pngBase64 = base64Encode(pngBytes);
      final server = _MockMcpServer(
        onToolCall: (id, params) async => http.StreamedResponse(
          Stream.value(utf8.encode(jsonEncode({
            'jsonrpc': '2.0',
            'id': id,
            'result': {
              'content': [
                {'type': 'text', 'text': 'Captured dashboard'},
                {'type': 'image', 'mimeType': 'image/png', 'data': pngBase64},
                {'type': 'image', 'mimeType': 'image/jpeg', 'data': pngBase64},
                {'type': 'image', 'mimeType': 'image/webp', 'data': pngBase64},
                // 4th valid image exceeds the max-3 cap.
                {'type': 'image', 'mimeType': 'image/png', 'data': pngBase64},
                // Unsupported mime type -> downgraded to text placeholder.
                {
                  'type': 'image',
                  'mimeType': 'image/svg+xml',
                  'data': base64Encode(utf8.encode('<svg/>')),
                },
                // Invalid base64 -> downgraded to text placeholder.
                {
                  'type': 'image',
                  'mimeType': 'image/png',
                  'data': '%%%not-base64%%%',
                },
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
        toolName: 'capture_screen',
        arguments: const {},
        active: () async => true,
      );

      expect(outcome.isError, isFalse);
      expect(outcome.images, hasLength(3));
      expect(outcome.images[0].mimeType, 'image/png');
      expect(outcome.images[0].width, 320);
      expect(outcome.images[0].height, 180);
      expect(outcome.images[0].dataUrl, 'data:image/png;base64,$pngBase64');
      expect(outcome.images[1].mimeType, 'image/jpeg');
      expect(outcome.images[2].mimeType, 'image/webp');
      expect(outcome.omittedImageCount, 1);
      expect(outcome.truncated, isTrue);
      expect(outcome.content, contains('Captured dashboard'));
      expect(outcome.content, contains('[Attached image 1: image/png (320x180)]'));
      expect(outcome.content, contains('Additional 1 image(s) omitted'));
      expect(
        outcome.content,
        contains('[Binary image content omitted: image/svg+xml]'),
      );
      expect(
        outcome.content,
        contains('[Binary image content omitted: image/png]'),
      );
    });
  });
}

Uint8List _minimalPng(int width, int height) {
  final out = BytesBuilder();
  out.add([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  final ihdrLen = ByteData(4)..setUint32(0, 13, Endian.big);
  out.add(ihdrLen.buffer.asUint8List());
  out.add(ascii.encode('IHDR'));
  final dims = ByteData(8)
    ..setUint32(0, width, Endian.big)
    ..setUint32(4, height, Endian.big);
  out.add(dims.buffer.asUint8List());
  out.add([8, 2, 0, 0, 0]);
  return out.toBytes();
}

class _MockMcpServer {
  _MockMcpServer({
    this.toolPages = const [],
    this.onToolCall,
    this.onRequest,
  });

  final List<({List<Map<String, Object?>> tools, String? nextCursor})> toolPages;
  final Future<http.StreamedResponse> Function(
      int id, Map<String, dynamic> params)? onToolCall;
  final void Function(http.BaseRequest request)? onRequest;

  final methods = <String>[];
  Map<String, String> lastHeaders = const {};
  var _pageIndex = 0;

  late final http.Client client = MockClient.streaming((request, body) async {
    onRequest?.call(request);
    if (request.method == 'DELETE') {
      return http.StreamedResponse(const Stream.empty(), 204);
    }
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
