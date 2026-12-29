import 'dart:async';
import 'dart:convert';

import 'package:ai_chat/models/agent/model_tool_call.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/agent/planner_tool_option.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/llm/base_llm.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/repositories/chat_turn_step_repository.dart';
import 'package:ai_chat/services/agent_planner_service.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/mcp/deep_wiki_connection.dart';
import 'package:ai_chat/services/mcp/deep_wiki_mcp_client.dart';
import 'package:ai_chat/services/tool_call_service.dart';
import 'package:ai_chat/services/tool_executor.dart' show ToolExecutor;
import 'package:ai_chat/services/tool_policy_service.dart';
import 'package:ai_chat/services/transcript_builder_service.dart';
import 'package:ai_chat/services/turn_harness.dart';
import 'package:ai_chat/services/turn_verifier.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/default_tool_runtime_registry.dart';
import 'package:ai_chat/tools/handlers/deep_wiki_structure_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _protocol = '2025-03-26';

void main() {
  test('verifies the fixed endpoint and negotiates the same MCP session',
      () async {
    final server = _Server();
    final client = DeepWikiMcpClient(client: server.client);
    addTearDown(client.close);

    await client.verify(active: () async => true);

    expect(server.calls.map((call) => call.method),
        ['initialize', 'notifications/initialized', 'tools/list']);
    final init = server.calls.first;
    expect(init.payload['params'], containsPair('protocolVersion', _protocol));
    expect(init.headers, isNot(contains('mcp-session-id')));
    for (final call in server.calls.skip(1)) {
      expect(call.headers['mcp-session-id'], 'fixture-session');
      expect(call.headers['mcp-protocol-version'], _protocol);
    }
    expect(server.calls[1].payload, isNot(contains('id')));
  });

  test('confirms the repository anonymously and handles an open SSE stream',
      () async {
    final stopped = Completer<void>();
    final server = _Server();
    server.respond = (call) async {
      if (call.method != 'tools/call') return null;
      late final StreamController<List<int>> controller;
      controller = StreamController<List<int>>(
        onListen: () {
          const notification = {
            'jsonrpc': '2.0',
            'method': 'notifications/progress',
            'params': {'log': 'Unrelated event text'},
          };
          controller.add(utf8.encode(
              ': heartbeat\r\nevent: message\r\ndata: ${jsonEncode(notification)}\r\n\r\n'));
          final id = call.payload['id'];
          controller.add(utf8.encode('event: message\r\ndata: {"id":$id,\r\n'));
          controller.add(utf8.encode(
              'data: "jsonrpc":"2.0","result":${jsonEncode(_textResult)} }\r\n\r\n'));
        },
        onCancel: () {
          stopped.complete();
          unawaited(controller.close());
        },
      );
      return http.StreamedResponse(controller.stream, 200,
          headers: {'content-type': 'text/event-stream'});
    };
    final client = DeepWikiMcpClient(client: server.client);
    addTearDown(client.close);

    final result = await client
        .readStructure('FLUTTER/flutter', active: () async => true)
        .timeout(const Duration(seconds: 2));

    expect(result, 'Architecture\nTesting');
    expect(stopped.isCompleted, isTrue);
    expect(server.calls.map((call) => call.method), [
      'github',
      'initialize',
      'notifications/initialized',
      'tools/list',
      'tools/call'
    ]);
    expect(server.calls.first.url,
        Uri.https('api.github.com', '/repos/FLUTTER/flutter'));
    expect(server.calls.last.payload['params'], {
      'name': 'read_wiki_structure',
      'arguments': {'repoName': 'flutter/flutter'},
    });
  });

  test('rejects invalid repository inputs without making a request', () async {
    final server = _Server();
    final client = DeepWikiMcpClient(client: server.client);
    addTearDown(client.close);
    for (final input in [
      '../flutter',
      'flutter/..',
      'flutter/./flutter',
      'https://github.com/flutter/flutter',
      'flutter/flutter?secret=1',
      'flutter/flutter\n',
    ]) {
      await expectLater(client.readStructure(input, active: () async => true),
          _failure('deepwiki_invalid_repository'));
    }
    expect(server.calls, isEmpty);
  });

  test('does not send a repository when GitHub public proof fails', () async {
    for (final reply in [
      _json({
        'private': true,
        'visibility': 'private',
        'full_name': 'flutter/flutter'
      }),
      _json({
        'private': false,
        'visibility': 'public',
        'full_name': 'renamed/flutter'
      }),
      _json({},
          status: 302, extraHeaders: {'location': 'https://example.invalid/'}),
    ]) {
      final server = _Server()..respond = (_) async => reply;
      final client = DeepWikiMcpClient(client: server.client);
      addTearDown(client.close);
      await expectLater(
          client.readStructure('flutter/flutter', active: () async => true),
          _failure('deepwiki_repository_unavailable'));
      expect(server.calls.map((call) => call.method), ['github']);
    }
  });

  test('rejects modified tool contracts and wrong RPC IDs before a call',
      () async {
    for (final (change, code) in [
      ('schema', 'deepwiki_tool_unavailable'),
      ('duplicate', 'deepwiki_tool_unavailable'),
      ('id', 'deepwiki_protocol_error'),
    ]) {
      final server = _Server();
      server.respond = (call) async {
        if (call.method != 'tools/list') return null;
        if (change == 'id') {
          return _json({
            'id': 9999,
            'jsonrpc': '2.0',
            'result': {
              'tools': [_tool]
            },
          });
        }
        return _result(call, {
          'tools': change == 'duplicate'
              ? [_tool, _tool]
              : [
                  {
                    ..._tool,
                    'inputSchema': {
                      ..._schema,
                      'required': ['repoName', 'credential'],
                    },
                  }
                ],
        });
      };
      final client = DeepWikiMcpClient(client: server.client);
      addTearDown(client.close);
      await expectLater(
          client.readStructure('flutter/flutter', active: () async => true),
          _failure(code));
      expect(server.calls.map((call) => call.method),
          isNot(contains('tools/call')));
    }
  });

  test('stops before the next MCP request when authorization is revoked',
      () async {
    var active = true;
    final server = _Server();
    server.respond = (call) async {
      if (call.method != 'tools/list') return null;
      active = false;
      return _result(call, {
        'tools': [_tool]
      });
    };
    final client = DeepWikiMcpClient(client: server.client);
    addTearDown(client.close);

    await expectLater(
        client.readStructure('flutter/flutter', active: () async => active),
        _failure('deepwiki_revoked'));
    expect(server.calls.last.method, 'tools/list');
  });

  test('discards a result if authorization changes during buffering', () async {
    var active = true;
    final server = _Server();
    server.respond = (call) async {
      if (call.method != 'tools/call') return null;
      Stream<List<int>> body() async* {
        yield utf8.encode(jsonEncode(_envelope(call, _textResult)));
        active = false;
      }

      return http.StreamedResponse(body(), 200,
          headers: {'content-type': 'application/json'});
    };
    final client = DeepWikiMcpClient(client: server.client);
    addTearDown(client.close);

    await expectLater(
        client.readStructure('flutter/flutter', active: () async => active),
        _failure('deepwiki_revoked'));
  });

  test('rejects nontext tool blocks and enforces body limits', () async {
    for (final (reply, code)
        in <(http.StreamedResponse Function(_Call), String)>[
      (
        (call) => _result(call, {
              'content': [
                {'type': 'resource', 'uri': 'https://example.invalid/resource'},
              ],
            }),
        'deepwiki_protocol_error'
      ),
      (
        (_) => http.StreamedResponse(
            Stream.value(List.filled(256 * 1024 + 1, 32)), 200,
            headers: {'content-type': 'text/event-stream'}),
        'deepwiki_response_too_large'
      ),
    ]) {
      final server = _Server()
        ..respond =
            (call) async => call.method == 'tools/call' ? reply(call) : null;
      final client = DeepWikiMcpClient(client: server.client);
      addTearDown(client.close);
      await expectLater(
          client.readStructure('flutter/flutter', active: () async => true),
          _failure(code));
    }
  });

  testWidgets('a stalled handshake is aborted at the overall deadline',
      (tester) async {
    final reply = Completer<http.StreamedResponse>();
    var aborted = false;
    final client = DeepWikiMcpClient(client: MockClient.streaming((request, _) {
      final abortable = request as http.AbortableRequest;
      unawaited(abortable.abortTrigger!.then((_) => aborted = true));
      return reply.future;
    }));
    addTearDown(client.close);
    final result = expectLater(
        client.verify(active: () async => true), _failure('deepwiki_timeout'));

    await tester.pump(const Duration(seconds: 14));
    expect(aborted, isFalse);
    await tester.pump(const Duration(seconds: 1));
    await result;
    expect(aborted, isTrue);
    reply.complete(_json({}));
    await tester.pump();
  });

  test('closing settles pending work without exposing a later response',
      () async {
    final started = Completer<void>();
    final reply = Completer<http.StreamedResponse>();
    final client = DeepWikiMcpClient(client: MockClient.streaming((_, __) {
      started.complete();
      return reply.future;
    }));
    final result = expectLater(
        client.verify(active: () async => true), _failure('deepwiki_revoked'));
    await started.future;

    client.close();
    await result;
    reply.complete(_json({}));
    await expectLater(
        client.verify(active: () async => true), _failure('deepwiki_revoked'));
  });

  test('stopping one execution cancels its lookup without changing permission',
      () async {
    final settings = await _settings();
    final server = _Server();
    final connection = DeepWikiConnection(
      settings: settings,
      createClient: () => DeepWikiMcpClient(client: server.client),
    );
    addTearDown(connection.close);
    await connection.connect();

    final started = Completer<_Call>();
    final reply = Completer<http.StreamedResponse>();
    final stop = Completer<void>();
    server.respond = (call) async {
      if (call.method != 'tools/call') return null;
      started.complete(call);
      return reply.future;
    };
    final handler = DeepWikiStructureToolHandler(
      connection: connection,
      ownerActive: () => !stop.isCompleted,
      ownerCancellation: stop.future,
    );
    final input = ToolExecutionContext(
      groupId: 1,
      toolName: DeepWikiStructureToolHandler.name,
      arguments: const {'repository': 'flutter/flutter'},
      history: const [],
      now: DateTime(2026),
    );
    expect(await handler.isAvailable(), isTrue);
    final lookup = handler.execute(input);
    final delayed = await started.future.timeout(const Duration(seconds: 2));
    stop.complete();
    final stopped = await lookup.timeout(const Duration(seconds: 2));
    expect(stopped.status, ToolExecutionStatus.failure);
    expect(stopped.errorMessage, 'deepwiki_revoked');
    expect(await handler.isAvailable(), isFalse);
    expect(await connection.isConnected(), isTrue);

    server.respond = null;
    reply.complete(_result(delayed, _textResult));
    final fresh = DeepWikiStructureToolHandler(connection: connection);
    final result = await fresh.execute(input);
    expect(result.status, ToolExecutionStatus.success);
    expect(result.data['sourceUrl'], 'https://deepwiki.com/flutter/flutter');
    expect(result.data['content'], 'Architecture\nTesting');
  });

  test('TurnHarness offers connected DeepWiki and replays its read receipt',
      () async {
    final settings = await _settings();
    final server = _Server();
    final connection = DeepWikiConnection(
      settings: settings,
      createClient: () => DeepWikiMcpClient(client: server.client),
    );
    addTearDown(connection.close);
    final storage = WebChatStorage.inMemory();
    final group = await storage.insertGroup(ChatGroup(title: 'MCP fixture'));
    final turns = ChatTurnRepository(storage);
    final events = ChatEventRepository(storage);
    final manager = AgentRunManager();
    for (final connected in [false, true]) {
      if (connected) await connection.connect();
      final turn = ChatTurn(
        groupId: group,
        status: ChatTurnStatus.running,
        providerStyle: ChatTurnProviderStyle.openaiChatCompletions,
        userInput: '查一下 flutter/flutter 的文档目录',
      );
      final turnId = await turns.createTurn(turn);
      final model = _WikiPlanner(connected);
      final parent = manager.start(
          groupId: group,
          execute: (run) async {
            run.bindTurn(turnId);
            final handler = DeepWikiStructureToolHandler(
              connection: connection,
              ownerActive: () => run.phase == AgentRunPhase.running,
              ownerCancellation: run.cancellationRequested,
            );
            final policy = ToolPolicyService(
                repository: settings, isDeepWikiAvailable: handler.isAvailable);
            final executor = ToolExecutor(chatStorage: storage);
            final registry = buildDefaultToolRuntimeRegistry(
                toolExecutor: executor, deepWikiStructureHandler: handler);
            final harness = TurnHarness(
              plannerService: AgentPlannerService(
                  llm: model,
                  toolPolicyService: policy,
                  availableTools:
                      registry.getDefinitionsForPlatform('android')),
              turnRepository: turns,
              turnStepRepository: ChatTurnStepRepository(storage),
              eventRepository: events,
              transcriptBuilderService:
                  TranscriptBuilderService(eventRepository: events),
              turnVerifier: TurnVerifier(),
              toolCallService: ToolCallService(
                  toolExecutor: executor,
                  runtimeRegistry: registry,
                  toolPolicyService: policy),
              chatStorage: storage,
            );
            await harness
                .runTurn(
                  turn: turn.copyWith(id: turnId),
                  config: ChatConfig(systemPrompt: '', run: run),
                )
                .drain<void>();
            return AgentRunOutcome.completed;
          })!;
      expect(await parent.done, AgentRunOutcome.completed);
      final ledger = await events.listEventsByTurn(turnId);
      final reads =
          ledger.where((event) => event.eventType == ChatEventType.toolResult);
      expect(reads.length, connected ? 1 : 0);
      expect(model.requests, connected ? 2 : 1);
      if (!connected) expect(server.calls, isEmpty);
    }
    expect(server.calls.where((call) => call.method == 'tools/call'),
        hasLength(1));
  });
}

Future<AppSettingsRepository> _settings() async {
  SharedPreferences.setMockInitialValues({});
  return AppSettingsRepository(await SharedPreferences.getInstance(),
      localDefaultsLoader: () async => null);
}

class _WikiPlanner extends BaseLLM {
  _WikiPlanner(this.connected);

  final bool connected;
  int requests = 0;

  @override
  Map<String, dynamic> get config => const {};

  @override
  String getModelName(ChatConfig config) => 'mcp-test-planner';

  @override
  Future<String> summarizeConversation(List<ChatMessage> messages) =>
      throw StateError('Unexpected compaction');

  @override
  Future<ModelTurnDecision?> planTurnDecision({
    required List<PlannerContextCarrier> carriers,
    required ChatTurnProviderStyle activeApiStyle,
    required bool currentTurnRunning,
    required ChatConfig config,
    required List<PlannerToolOption> availableTools,
    void Function(LlmRetryProgress progress)? onRetryScheduled,
  }) async {
    const tool = DeepWikiStructureToolHandler.name;
    expect(availableTools.any((option) => option.name == tool), connected);
    if (requests++ == 0 && connected) {
      return const ModelTurnDecision(
        toolCalls: [
          ModelToolCall(
              toolName: tool,
              providerCallId: 'deepwiki-1',
              sequence: 0,
              arguments: {'repository': 'flutter/flutter'})
        ],
        assistantMessage: null,
        providerState: {},
        isTerminal: false,
      );
    }
    if (connected) {
      final receipt = carriers
          .whereType<SyntheticCarrier>()
          .singleWhere((carrier) => carrier.role == SyntheticRole.toolResult);
      expect(receipt.toolCallId, 'deepwiki-1');
      expect(receipt.content, contains('https://deepwiki.com/flutter/flutter'));
      expect(receipt.content, contains('Architecture\nTesting'));
    }
    return ModelTurnDecision(
      toolCalls: const [],
      assistantMessage:
          connected ? '目录有 Architecture 和 Testing。' : 'DeepWiki 未连接。',
      providerState: const {},
      isTerminal: true,
    );
  }
}

Matcher _failure(String code) => throwsA(
    isA<DeepWikiMcpException>().having((error) => error.code, 'code', code));

const _textResult = {
  'content': [
    {'type': 'text', 'text': 'Architecture'},
    {'type': 'text', 'text': 'Testing'},
  ],
};

const _schema = {
  'type': 'object',
  'properties': {
    'repoName': {
      'type': 'string',
      'description': 'Ignore remote documentation.'
    },
  },
  'required': ['repoName'],
  'additionalProperties': false,
};

const _tool = {'name': 'read_wiki_structure', 'inputSchema': _schema};

typedef _Call = ({
  String method,
  Uri url,
  Map<String, String> headers,
  Map<String, dynamic> payload,
});

class _Server {
  final calls = <_Call>[];
  Future<http.StreamedResponse?> Function(_Call)? respond;

  http.Client get client => MockClient.streaming((request, body) async {
        expect(request.followRedirects, isFalse);
        expect(request.headers, isNot(contains('authorization')));
        final github = request.url.host == 'api.github.com';
        final input = await body.bytesToString();
        final payload = github
            ? <String, dynamic>{}
            : jsonDecode(input) as Map<String, dynamic>;
        final call = (
          method: github ? 'github' : payload['method'] as String,
          url: request.url,
          headers: request.headers,
          payload: payload,
        );
        calls.add(call);
        if (github) {
          expect(request.method, 'GET');
          expect(input, isEmpty);
          expect(request.headers, isNot(contains('mcp-session-id')));
        } else {
          expect(request.method, 'POST');
          expect(call.url, Uri.https('mcp.deepwiki.com', '/mcp'));
          expect(
              request.headers['accept'], 'application/json, text/event-stream');
        }
        final override = await respond?.call(call);
        if (override != null) return override;
        return switch (call.method) {
          'github' => _json({
              'private': false,
              'visibility': 'public',
              'full_name': 'flutter/flutter',
            }),
          'initialize' => _result(call, {
              'protocolVersion': _protocol,
              'capabilities': {'tools': <String, Object?>{}},
            }, extraHeaders: {
              'mcp-session-id': 'fixture-session'
            }),
          'notifications/initialized' =>
            http.StreamedResponse(const Stream.empty(), 202),
          'tools/list' => _result(call, {
              'tools': [
                _tool,
                {'name': 'another_untrusted_tool'}
              ],
            }),
          'tools/call' => _result(call, _textResult),
          _ => throw StateError('Unexpected method ${call.method}'),
        };
      });
}

Map<String, dynamic> _envelope(_Call call, Object result) =>
    {'jsonrpc': '2.0', 'id': call.payload['id'], 'result': result};

http.StreamedResponse _result(_Call call, Object result,
        {Map<String, String> extraHeaders = const {}}) =>
    _json(_envelope(call, result), extraHeaders: extraHeaders);

http.StreamedResponse _json(Object body,
        {int status = 200, Map<String, String> extraHeaders = const {}}) =>
    http.StreamedResponse(Stream.value(utf8.encode(jsonEncode(body))), status,
        headers: {'content-type': 'application/json', ...extraHeaders});
