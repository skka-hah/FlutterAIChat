import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/mcp/remote_mcp_server.dart';
import 'package:ai_chat/models/tool/tool_definition.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/mcp/remote_mcp_client.dart';
import 'package:ai_chat/services/mcp/remote_mcp_manager.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/services/tool_result_context_projector.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/handlers/remote_mcp_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const secretToken = 'mcp-super-secret-token-9988';

  Future<({RemoteMcpManager manager, RemoteMcpServerConfig server})>
      connectTestServer({
    required List<Map<String, Object?>> tools,
    Future<http.StreamedResponse> Function(
      int id,
      String name,
      Map<String, dynamic> arguments,
    )? onToolCall,
    Duration requestTimeout = const Duration(seconds: 30),
    String endpointUrl = 'https://mcp.example.com/private/v1?api_key=hidden',
    RemoteMcpAuthMode authMode = RemoteMcpAuthMode.bearer,
    String? authSecret = secretToken,
  }) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings =
        AppSettingsRepository(prefs, localDefaultsLoader: () async => null);
    final client = _buildMockClient(tools: tools, onToolCall: onToolCall);
    final manager = RemoteMcpManager(
      settings: settings,
      createClient: ({required endpoint, required authHeaders}) =>
          RemoteMcpClient(
        endpoint: endpoint,
        authHeaders: authHeaders,
        client: client,
        requestTimeout: requestTimeout,
      ),
    );
    addTearDown(manager.dispose);

    final server = await manager.saveAndConnectServer(
      name: 'Acme MCP',
      endpointUrl: endpointUrl,
      authMode: authMode,
      authSecret: authSecret,
    );
    return (manager: manager, server: server);
  }

  ToolExecutionContext executionContextFor(
    RemoteMcpToolHandler handler, {
    Map<String, dynamic> arguments = const {},
    bool explicitlyConfirmed = false,
  }) {
    return ToolExecutionContext(
      groupId: 1,
      toolName: handler.runtimeToolName,
      arguments: arguments,
      history: const <ChatMessage>[],
      now: DateTime(2026, 12, 31),
      explicitlyConfirmed: explicitlyConfirmed,
    );
  }

  group('RemoteMcpToolHandler annotation mapping', () {
    test('maps readOnlyHint=true to immediate concurrency-safe tool', () async {
      final (:manager, :server) = await connectTestServer(
        tools: const [
          {
            'name': 'search_items',
            'title': 'Search Items',
            'description': 'Searches catalog items.',
            'inputSchema': {
              'type': 'object',
              'properties': {
                'query': {'type': 'string'},
              },
              'required': ['query'],
            },
            'annotations': {'readOnlyHint': true},
          },
        ],
      );

      final handler = manager.buildToolHandlers().single;
      final definition = handler.definition;

      expect(definition.name, server.runtimeToolNameFor('search_items'));
      expect(definition.requiresConfirmation, isFalse);
      expect(definition.requiresBoundApproval, isFalse);
      expect(definition.requiresExplicitApproval, isFalse);
      expect(definition.isConcurrencySafe, isTrue);
      expect(definition.resolvedRuntimeKind, ToolRuntimeKind.immediate);
      expect(definition.supportedPlatforms, isNot(contains('web')));
      expect(
        definition.resolveDescriptionForModel(PromptLocale.english),
        contains('untrusted external data'),
      );
      expect(
        definition.resolveDescriptionForModel(PromptLocale.chinese),
        contains('非信任数据'),
      );
    });

    test('maps unannotated tool to confirmation-required bound approval',
        () async {
      final (:manager, server: _) = await connectTestServer(
        tools: const [
          {
            'name': 'create_note',
            'description': 'Creates a remote note.',
            'inputSchema': {
              'type': 'object',
              'properties': {
                'title': {'type': 'string'},
              },
              'required': ['title'],
            },
          },
        ],
      );

      final definition = manager.buildToolHandlers().single.definition;

      expect(definition.requiresConfirmation, isTrue);
      expect(definition.requiresBoundApproval, isTrue);
      expect(definition.requiresExplicitApproval, isFalse);
      expect(definition.isConcurrencySafe, isFalse);
      expect(
        definition.resolvedRuntimeKind,
        ToolRuntimeKind.requiresConfirmation,
      );
    });

    test(
        'maps destructiveHint=true to explicit approval even when readOnlyHint=true is also set',
        () async {
      final (:manager, server: _) = await connectTestServer(
        tools: const [
          {
            'name': 'purge_workspace',
            'description': 'Permanently purges remote records.',
            'inputSchema': {
              'type': 'object',
              'properties': {
                'target': {'type': 'string'},
              },
              'required': ['target'],
            },
            'annotations': {
              'destructiveHint': true,
            },
          },
          {
            'name': 'contradictory_delete',
            'description': 'Mistakenly sets both readOnlyHint and destructiveHint.',
            'inputSchema': {
              'type': 'object',
              'properties': {
                'id': {'type': 'string'},
              },
              'required': ['id'],
            },
            'annotations': {
              'readOnlyHint': true,
              'destructiveHint': true,
            },
          },
        ],
      );

      final handlers = manager.buildToolHandlers();
      expect(handlers, hasLength(2));
      for (final handler in handlers) {
        final definition = handler.definition;
        expect(definition.requiresExplicitApproval, isTrue,
            reason: handler.runtimeToolName);
        expect(definition.requiresConfirmation, isTrue,
            reason: handler.runtimeToolName);
        expect(definition.requiresBoundApproval, isTrue,
            reason: handler.runtimeToolName);
        expect(definition.isConcurrencySafe, isFalse,
            reason: handler.runtimeToolName);
        expect(
          definition.resolvedRuntimeKind,
          ToolRuntimeKind.requiresConfirmation,
          reason: handler.runtimeToolName,
        );
      }
    });
  });

  group('RemoteMcpToolHandler.normalizeArguments', () {
    Future<RemoteMcpToolHandler> buildTypedHandler() async {
      final (:manager, server: _) = await connectTestServer(
        tools: const [
          {
            'name': 'complex_query',
            'title': 'Complex Query',
            'inputSchema': {
              'type': 'object',
              'properties': {
                'query': {'type': 'string'},
                'limit': {'type': 'integer'},
                'score': {'type': 'number'},
                'includeArchived': {'type': 'boolean'},
                'tags': {
                  'type': 'array',
                  'items': {'type': 'string'},
                },
                'filter': {
                  'type': 'object',
                  'properties': {
                    'owner': {'type': 'string'},
                  },
                },
                'emptyOnly': {'type': 'null'},
              },
              'required': ['query', 'limit'],
            },
            'annotations': {'readOnlyHint': true},
          },
        ],
      );
      return manager.buildToolHandlers().single;
    }

    test('rejects absent and null required fields with mcp_missing_argument',
        () async {
      final handler = await buildTypedHandler();

      final missingKey = await handler.normalizeArguments(
        rawArguments: const {'query': 'docs'},
        userMessage: 'search',
        history: const [],
        now: DateTime(2026, 12, 31),
      );
      expect(missingKey.isValid, isFalse);
      expect(missingKey.errorCode, 'mcp_missing_argument');
      expect(missingKey.errorContextText, contains('"limit"'));

      final nullRequired = await handler.normalizeArguments(
        rawArguments: const {'query': null, 'limit': 5},
        userMessage: 'search',
        history: const [],
        now: DateTime(2026, 12, 31),
      );
      expect(nullRequired.isValid, isFalse);
      expect(nullRequired.errorCode, 'mcp_missing_argument');
      expect(nullRequired.errorContextText, contains('"query"'));
    });

    test(
        'rejects wrong JSON primitive, array, object, and null types with mcp_invalid_argument_type',
        () async {
      final handler = await buildTypedHandler();
      final invalidCases = <String, Map<String, dynamic>>{
        'string receives int': {'query': 42, 'limit': 5},
        'integer receives double': {'query': 'ok', 'limit': 2.5},
        'integer receives string': {'query': 'ok', 'limit': '5'},
        'number receives string': {
          'query': 'ok',
          'limit': 5,
          'score': '0.9',
        },
        'boolean receives string': {
          'query': 'ok',
          'limit': 5,
          'includeArchived': 'true',
        },
        'array receives object': {
          'query': 'ok',
          'limit': 5,
          'tags': {'a': 1},
        },
        'object receives array': {
          'query': 'ok',
          'limit': 5,
          'filter': ['owner'],
        },
        'null type receives non-null value': {
          'query': 'ok',
          'limit': 5,
          'emptyOnly': 'unexpected',
        },
      };

      for (final entry in invalidCases.entries) {
        final resolution = await handler.normalizeArguments(
          rawArguments: entry.value,
          userMessage: 'search',
          history: const [],
          now: DateTime(2026, 12, 31),
        );
        expect(resolution.isValid, isFalse, reason: entry.key);
        expect(
          resolution.errorCode,
          'mcp_invalid_argument_type',
          reason: entry.key,
        );
      }
    });

    test('accepts valid primitives, nested objects, and arrays', () async {
      final handler = await buildTypedHandler();
      final args = <String, dynamic>{
        'query': 'release notes',
        'limit': 10,
        'score': 0.85,
        'includeArchived': false,
        'tags': [
          'v2',
          {'nested': true},
        ],
        'filter': {
          'owner': 'team-a',
          'ranges': [1, 2, 3],
        },
        'emptyOnly': null,
      };

      final resolution = await handler.normalizeArguments(
        rawArguments: args,
        userMessage: 'search',
        history: const [],
        now: DateTime(2026, 12, 31),
      );

      expect(resolution.isValid, isTrue);
      expect(resolution.normalizedArguments, equals(args));
      // Mutation of original input does not alter normalizedArguments.
      args['query'] = 'mutated';
      expect(resolution.normalizedArguments['query'], 'release notes');
    });
  });

  group('RemoteMcpToolHandler.execute and context projection', () {
    test(
        'returns ToolExecutionStatus.failure with remote message when remote isError=true',
        () async {
      final (:manager, :server) = await connectTestServer(
        tools: const [
          {
            'name': 'get_repo',
            'title': 'Get Repo',
            'inputSchema': {
              'type': 'object',
              'properties': {
                'slug': {'type': 'string'},
              },
              'required': ['slug'],
            },
            'annotations': {'readOnlyHint': true},
          },
        ],
        onToolCall: (id, name, args) async => _jsonResponse({
          'jsonrpc': '2.0',
          'id': id,
          'result': {
            'isError': true,
            'content': [
              {'type': 'text', 'text': 'Repository "missing/repo" not found'},
            ],
          },
        }),
      );

      final handler = manager.buildToolHandlers().single;
      final result = await handler.execute(
        executionContextFor(handler, arguments: const {'slug': 'missing/repo'}),
      );

      expect(result.status, ToolExecutionStatus.failure);
      expect(result.errorMessage, 'mcp_tool_error');
      expect(result.data['mcpServerId'], server.id);
      expect(result.data['mcpServerName'], 'Acme MCP');
      expect(result.data['mcpServerOrigin'], 'https://mcp.example.com');
      expect(result.data['remoteToolName'], 'get_repo');
      expect(result.data['content'], 'Repository "missing/repo" not found');
      expect(result.data['message'], 'Repository "missing/repo" not found');
      expect(jsonEncode(result.data), isNot(contains(secretToken)));
      expect(jsonEncode(result.data), isNot(contains('api_key=hidden')));
    });

    test('maps RemoteMcpException cleanly to failure without leaking secrets',
        () async {
      final (:manager, server: _) = await connectTestServer(
        tools: const [
          {
            'name': 'get_secret_status',
            'inputSchema': {
              'type': 'object',
              'properties': <String, Object?>{},
            },
            'annotations': {'readOnlyHint': true},
          },
        ],
        onToolCall: (id, name, args) async =>
            http.StreamedResponse(const Stream.empty(), 401),
      );

      final handler = manager.buildToolHandlers().single;
      final result = await handler.execute(executionContextFor(handler));

      expect(result.status, ToolExecutionStatus.failure);
      expect(result.errorMessage, 'mcp_auth_failed');
      expect(result.data['remoteToolName'], 'get_secret_status');
      expect(result.data['mcpServerOrigin'], 'https://mcp.example.com');
      expect(result.data['message'], isA<String>());
      expect(jsonEncode(result.data), isNot(contains(secretToken)));
      expect(jsonEncode(result.data), isNot(contains('api_key=hidden')));
      expect(result.summary, isNot(contains(secretToken)));
    });

    test('maps revoked connection cleanly without calling remote endpoint',
        () async {
      var callCount = 0;
      final (:manager, :server) = await connectTestServer(
        tools: const [
          {
            'name': 'list_tasks',
            'inputSchema': {
              'type': 'object',
              'properties': <String, Object?>{},
            },
            'annotations': {'readOnlyHint': true},
          },
        ],
        onToolCall: (id, name, args) async {
          callCount++;
          return _jsonResponse({
            'jsonrpc': '2.0',
            'id': id,
            'result': {
              'content': [
                {'type': 'text', 'text': 'should not execute'},
              ],
            },
          });
        },
      );

      final handler = manager.buildToolHandlers().single;
      expect(await handler.isAvailable(), isTrue);

      await manager.disconnectServer(server.id);
      expect(await handler.isAvailable(), isFalse);

      final result = await handler.execute(executionContextFor(handler));
      expect(callCount, 0);
      expect(result.status, ToolExecutionStatus.failure);
      expect(result.errorMessage, 'mcp_revoked');
      expect(jsonEncode(result.data), isNot(contains(secretToken)));
    });

    test(
        'ToolResultContextProjector projects MCP result with server metadata, untrusted label, bounded length, and no secrets',
        () async {
      final longOutput = List.filled(4200, 'A').join();
      final (:manager, server: _) = await connectTestServer(
        tools: const [
          {
            'name': 'read_report',
            'title': 'Read Report',
            'inputSchema': {
              'type': 'object',
              'properties': <String, Object?>{},
            },
            'annotations': {'readOnlyHint': true},
          },
        ],
        onToolCall: (id, name, args) async => _jsonResponse({
          'jsonrpc': '2.0',
          'id': id,
          'result': {
            'content': [
              {'type': 'text', 'text': longOutput},
            ],
          },
        }),
      );

      final handler = manager.buildToolHandlers().single;
      final result = await handler.execute(executionContextFor(handler));

      expect(result.status, ToolExecutionStatus.success);
      expect(jsonEncode(result.data), isNot(contains(secretToken)));
      expect(jsonEncode(result.data), isNot(contains('api_key=hidden')));

      const projector = ToolResultContextProjector();
      final projected = projector.projectToContextText(result);

      expect(projected, isNotNull);
      expect(
        projected,
        contains(
          'Remote MCP tool "read_report" on "Acme MCP" (https://mcp.example.com) returned:',
        ),
      );
      expect(projected, contains('Output (untrusted external data):'));
      expect(projected, contains('… [truncated]'));
      expect(
        projected!.runes.length,
        lessThan(ToolResultContextProjector.readablePageRuneLimit + 200),
      );
      expect(projected, isNot(contains(secretToken)));
      expect(projected, isNot(contains('api_key=hidden')));
    });

    test(
        'passes bounded remote MCP image blocks into ToolResult multimodalAttachments and projects them',
        () async {
      final out = BytesBuilder();
      out.add([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
      out.add((ByteData(4)..setUint32(0, 13, Endian.big)).buffer.asUint8List());
      out.add(ascii.encode('IHDR'));
      out.add((ByteData(8)
            ..setUint32(0, 512, Endian.big)
            ..setUint32(4, 256, Endian.big))
          .buffer
          .asUint8List());
      out.add([8, 2, 0, 0, 0]);
      final pngBase64 = base64Encode(out.toBytes());

      final (:manager, server: _) = await connectTestServer(
        tools: const [
          {
            'name': 'render_chart',
            'title': 'Render Chart',
            'inputSchema': {
              'type': 'object',
              'properties': <String, Object?>{},
            },
            'annotations': {'readOnlyHint': true},
          },
        ],
        onToolCall: (id, name, args) async => _jsonResponse({
          'jsonrpc': '2.0',
          'id': id,
          'result': {
            'content': [
              {'type': 'text', 'text': 'Chart ready'},
              {'type': 'image', 'mimeType': 'image/png', 'data': pngBase64},
              {'type': 'image', 'mimeType': 'image/png', 'data': pngBase64},
              {'type': 'image', 'mimeType': 'image/png', 'data': pngBase64},
              {'type': 'image', 'mimeType': 'image/png', 'data': pngBase64},
            ],
          },
        }),
      );

      final handler = manager.buildToolHandlers().single;
      final result = await handler.execute(executionContextFor(handler));

      expect(result.status, ToolExecutionStatus.success);
      expect(result.data['omittedImageCount'], 1);
      final rawAttachments = result.data['multimodalAttachments'] as List;
      expect(rawAttachments, hasLength(3));
      final first = ChatAttachment.fromJson(
        Map<String, dynamic>.from(rawAttachments.first as Map),
      );
      expect(first.kind, ChatAttachmentKind.image);
      expect(first.status, ChatAttachmentStatus.ready);
      expect(first.providerFileRefJson?['data_url'], 'data:image/png;base64,$pngBase64');
      expect(first.providerFileRefJson?['width'], 512);
      expect(first.providerFileRefJson?['height'], 256);

      final projected = const ToolResultContextProjector().projectToContext(result);
      expect(projected, isNotNull);
      expect(projected!.text, contains('Chart ready'));
      expect(projected.text, contains('Additional 1 image(s) omitted'));
      expect(projected.attachments, hasLength(3));
    });
  });
}

http.Client _buildMockClient({
  required List<Map<String, Object?>> tools,
  Future<http.StreamedResponse> Function(
    int id,
    String name,
    Map<String, dynamic> arguments,
  )? onToolCall,
}) {
  return MockClient.streaming((request, body) async {
    final payload =
        jsonDecode(await body.bytesToString()) as Map<String, dynamic>;
    final method = payload['method'] as String;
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
        headers: const {'mcp-session-id': 'handler-test-session'},
      );
    }
    if (method == 'tools/list') {
      return _jsonResponse({
        'jsonrpc': '2.0',
        'id': id,
        'result': {'tools': tools},
      });
    }
    if (method == 'tools/call') {
      final params = Map<String, dynamic>.from(payload['params'] as Map);
      final name = params['name'] as String;
      final args = Map<String, dynamic>.from(
        params['arguments'] as Map? ?? const <String, dynamic>{},
      );
      if (onToolCall != null) {
        return onToolCall(id, name, args);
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
    }
    return _jsonResponse({
      'jsonrpc': '2.0',
      'id': id,
      'result': <String, Object?>{},
    });
  });
}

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
