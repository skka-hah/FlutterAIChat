import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/models/agent/agent_loop_limits.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/models/llm/base_llm.dart';
import 'package:ai_chat/models/llm/configurable_http_llm.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/llm/llm_network_error.dart';
import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/models/llm/runtime/openai_responses_runtime.dart';
import 'package:ai_chat/models/llm/runtime/protocol_execution_runtime.dart';
import 'package:ai_chat/models/llm/runtime/protocol_request_spec.dart';
import 'package:ai_chat/models/llm/runtime/protocol_runtime_registry.dart';
import 'package:ai_chat/models/llm/streaming_message_event.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/llm_local_defaults.dart';
import 'package:ai_chat/services/agent_planner_service.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:openai_dart/openai_dart.dart' as oai;
import 'package:shared_preferences/shared_preferences.dart';

import '../../testing/testing.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Real IO two-phase connect vs. response timeout', () {
    HttpOverrides? previousOverrides;

    setUp(() {
      previousOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
    });

    tearDown(() {
      HttpOverrides.global = previousOverrides;
    });

    test(
        'blackholed TLS handshake fails fast at connectTimeout instead of waiting idleTimeout',
        () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final accepted = <Socket>[];
      server.listen(accepted.add);
      addTearDown(() async {
        for (final socket in accepted) {
          socket.destroy();
        }
        await server.close();
      });

      final runtime = OpenAiResponsesRuntime(
        connectTimeout: const Duration(milliseconds: 250),
      );
      final stopwatch = Stopwatch()..start();

      Object? caught;
      try {
        await runtime.streamExecute(
          requestSpec: _responsesSpec(),
          runtimeConfig: LLMConfig(
            apiKey: 'test-key',
            apiUrl: 'https://127.0.0.1:${server.port}/v1',
            model: 'gpt-test',
            apiStyle: ApiStyle.responses,
          ),
          idleTimeout: const Duration(seconds: 10),
        );
      } catch (error) {
        caught = error;
      }
      stopwatch.stop();

      expect(caught, isA<LlmTimeoutException>());
      final timeout = caught as LlmTimeoutException;
      expect(timeout.kind, LlmFailureKind.connectTimeout);
      expect(timeout.phase, LlmRequestPhase.connecting);
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 3)));
    });

    test(
        'slow server TTFB succeeds when TCP connect is fast even if TTFB exceeds connectTimeout',
        () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        await request.drain<void>();
        // allow-real-delay: verify connectTimeout does not expire during slow server TTFB
        await Future<void>.delayed(const Duration(milliseconds: 350));
        request.response.statusCode = 200;
        request.response.headers.set('content-type', 'text/event-stream');
        request.response.write(
          'data: {"type":"response.output_text.delta","output_index":0,"delta":"ok"}\n\n'
          'data: {"type":"response.completed","response":{"id":"resp_1","output":[]}}\n\n',
        );
        await request.response.close();
      });
      addTearDown(() => server.close(force: true));

      final runtime = OpenAiResponsesRuntime(
        connectTimeout: const Duration(milliseconds: 150),
      );
      final result = await runtime.streamExecute(
        requestSpec: _responsesSpec(),
        runtimeConfig: LLMConfig(
          apiKey: 'test-key',
          apiUrl: 'http://127.0.0.1:${server.port}/v1',
          model: 'gpt-test',
          apiStyle: ApiStyle.responses,
        ),
        idleTimeout: const Duration(seconds: 2),
      );
      final events = await result.events.toList();
      expect(events, isNotEmpty);
    });

    test(
        'stalled response headers after connect classify as responseTimeout, not connectTimeout',
        () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final pendingResponses = <HttpResponse>[];
      server.listen((request) async {
        await request.drain<void>();
        pendingResponses.add(request.response);
      });
      addTearDown(() async {
        for (final response in pendingResponses) {
          response.detachSocket().then((s) => s.destroy()).ignore();
        }
        await server.close(force: true);
      });

      final runtime = OpenAiResponsesRuntime(
        connectTimeout: const Duration(seconds: 2),
      );
      Object? caught;
      try {
        await runtime.streamExecute(
          requestSpec: _responsesSpec(),
          runtimeConfig: LLMConfig(
            apiKey: 'test-key',
            apiUrl: 'http://127.0.0.1:${server.port}/v1',
            model: 'gpt-test',
            apiStyle: ApiStyle.responses,
          ),
          idleTimeout: const Duration(milliseconds: 250),
        );
      } catch (error) {
        caught = error;
      }

      expect(caught, isA<LlmTimeoutException>());
      final timeout = caught as LlmTimeoutException;
      expect(timeout.kind, LlmFailureKind.responseTimeout);
      expect(timeout.phase, LlmRequestPhase.waitingFirstByte);
    });
  });

  group('ConfigurableHttpLLM scenario-based fail-fast and retries', () {
    test('offline network fails immediately with zero retries', () async {
      var attempts = 0;
      final retries = <LlmRetryProgress>[];
      final llm = await _buildLlm(
        httpClient: FakeHttpClient(
          handler: (_) async {
            attempts += 1;
            throw const SocketException('Network is unreachable');
          },
        ),
      );

      await expectLater(
        () => _runPlanner(llm, onRetryScheduled: retries.add),
        throwsA(isA<LlmNetworkException>().having(
          (e) => e.kind,
          'kind',
          LlmFailureKind.offline,
        )),
      );
      expect(attempts, 1);
      expect(retries, isEmpty);
    });

    test('TLS handshake failure fails immediately with zero retries', () async {
      var attempts = 0;
      final retries = <LlmRetryProgress>[];
      final llm = await _buildLlm(
        httpClient: FakeHttpClient(
          handler: (_) async {
            attempts += 1;
            throw const HandshakeException('CERTIFICATE_VERIFY_FAILED');
          },
        ),
      );

      await expectLater(
        () => _runPlanner(llm, onRetryScheduled: retries.add),
        throwsA(isA<LlmNetworkException>().having(
          (e) => e.kind,
          'kind',
          LlmFailureKind.tlsHandshake,
        )),
      );
      expect(attempts, 1);
      expect(retries, isEmpty);
    });

    test('connectTimeout caps retries at 2 attempts instead of 5', () async {
      var attempts = 0;
      final retries = <LlmRetryProgress>[];
      final llm = await _buildLlm(
        httpClient: FakeHttpClient(
          handler: (_) async {
            attempts += 1;
            throw LlmTimeoutException(
              kind: LlmFailureKind.connectTimeout,
              phase: LlmRequestPhase.connecting,
              message: 'connect timeout',
              duration: const Duration(seconds: 12),
              host: 'api.example.com',
            );
          },
        ),
      );

      await expectLater(
        () => _runPlanner(llm, onRetryScheduled: retries.add),
        throwsA(isA<LlmTimeoutException>().having(
          (e) => e.kind,
          'kind',
          LlmFailureKind.connectTimeout,
        )),
      );
      expect(attempts, 2);
      expect(retries, hasLength(1));
      expect(retries.single.attempt, 1);
      expect(retries.single.maxAttempts, 2);
    });

    test('DNS failure caps retries at 2 attempts instead of 5', () async {
      var attempts = 0;
      final retries = <LlmRetryProgress>[];
      final llm = await _buildLlm(
        httpClient: FakeHttpClient(
          handler: (_) async {
            attempts += 1;
            throw const SocketException('Failed host lookup: api.example.com');
          },
        ),
      );

      await expectLater(
        () => _runPlanner(llm, onRetryScheduled: retries.add),
        throwsA(isA<LlmNetworkException>().having(
          (e) => e.kind,
          'kind',
          LlmFailureKind.dnsLookup,
        )),
      );
      expect(attempts, 2);
      expect(retries, hasLength(1));
      expect(retries.single.maxAttempts, 2);
    });

    test('HTTP 401 fails immediately with zero retries', () async {
      var attempts = 0;
      final retries = <LlmRetryProgress>[];
      final llm = await _buildLlm(
        httpClient: FakeHttpClient(
          handler: (_) async {
            attempts += 1;
            return http.Response(
              jsonEncode({
                'error': {'message': 'Invalid API key'}
              }),
              401,
              headers: {'content-type': 'application/json'},
            );
          },
        ),
      );

      await expectLater(
        () => _runPlanner(llm, onRetryScheduled: retries.add),
        throwsA(isA<LlmNetworkException>()
            .having((e) => e.kind, 'kind', LlmFailureKind.authError)
            .having((e) => e.httpStatus, 'httpStatus', 401)),
      );
      expect(attempts, 1);
      expect(retries, isEmpty);
    });

    test('HTTP 429 retries once and recovers when next attempt succeeds',
        () async {
      var attempts = 0;
      final retries = <LlmRetryProgress>[];
      final llm = await _buildLlm(
        httpClient: FakeHttpClient(
          handler: (_) async {
            attempts += 1;
            if (attempts == 1) {
              return http.Response(
                jsonEncode({
                  'error': {'message': 'Rate limit exceeded'}
                }),
                429,
                headers: {
                  'content-type': 'application/json',
                  'retry-after': '1',
                },
              );
            }
            return http.Response(
              jsonEncode({
                'choices': [
                  {
                    'message': {'role': 'assistant', 'content': '限流恢复后成功'}
                  }
                ],
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          },
        ),
      );

      final decision = await _runPlanner(llm, onRetryScheduled: retries.add);
      expect(attempts, 2);
      expect(retries, hasLength(1));
      expect(retries.single.maxAttempts, 2);
      expect(decision?.assistantMessage, '限流恢复后成功');
    });

    test('HTML 502 gateway error does not crash JSON decoding and retries',
        () async {
      var attempts = 0;
      final retries = <LlmRetryProgress>[];
      final llm = await _buildLlm(
        httpClient: FakeHttpClient(
          handler: (_) async {
            attempts += 1;
            if (attempts <= 2) {
              return http.Response(
                '<html><body>502 Bad Gateway</body></html>',
                502,
                headers: {'content-type': 'text/html'},
                reasonPhrase: 'Bad Gateway',
              );
            }
            return http.Response(
              jsonEncode({
                'choices': [
                  {
                    'message': {'role': 'assistant', 'content': '网关恢复成功'}
                  }
                ],
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          },
        ),
      );

      final decision = await _runPlanner(llm, onRetryScheduled: retries.add);
      expect(attempts, 3);
      expect(retries, hasLength(2));
      expect(retries.first.maxAttempts, 3);
      expect(decision?.assistantMessage, '网关恢复成功');
    });

    test(
        'mid-stream drop after partial content does not silently retry from scratch',
        () async {
      var attempts = 0;
      final retries = <LlmRetryProgress>[];
      final runtime = _ScriptedStreamRuntime(() {
        attempts += 1;
        return ProtocolStreamExecutionResult(
          events: Stream<StreamingMessageEvent>.fromIterable([
            const StreamingContentBlockDeltaEvent(
              messageId: 'msg_1',
              contentBlockId: 'txt_1',
              deltaType: StreamingContentDeltaType.text,
              value: '部分内容',
            ),
          ]).followedBy(
            Stream<StreamingMessageEvent>.error(
              const SocketException('Connection reset by peer'),
            ),
          ),
        );
      });

      final llm = await _buildLlm(
        runtimeRegistry: ProtocolRuntimeRegistry(
          runtimes: {ApiStyle.chatCompletions: runtime},
        ),
      );

      await expectLater(
        () => _runPlanner(llm, onRetryScheduled: retries.add),
        throwsA(isA<LlmNetworkException>()
            .having((e) => e.kind, 'kind', LlmFailureKind.streamInterrupted)
            .having((e) => e.hasReceivedContent, 'hasReceivedContent', isTrue)),
      );
      expect(attempts, 1);
      expect(retries, isEmpty);
    });
  });

  group('AgentPlannerService friendly failure guidance', () {
    Future<ModelTurnDecision> runWithError(Object error) async {
      final service = AgentPlannerService(
        llm: FakeBaseLLM(
          modelName: 'gpt-test',
          onPlanTurnDecision: (_) async => throw error,
        ),
      );
      final decision = await service.planNextDecision(
        turn: ChatTurn(
          id: 1,
          groupId: 1,
          userInput: '你好',
          status: ChatTurnStatus.running,
          providerStyle: ChatTurnProviderStyle.openaiResponses,
          modelName: 'gpt-test',
        ),
        transcript: [
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 1,
            eventType: ChatEventType.userMessage,
            role: MessageRole.user,
            content: '你好',
          ),
        ],
        steps: const [],
        config: ChatConfig(systemPrompt: ''),
        limits: const AgentLoopLimits(),
        carriers: const [SyntheticCarrier.user('你好')],
        activeApiStyle: ChatTurnProviderStyle.openaiResponses,
        currentTurnRunning: false,
      );
      return decision!;
    }

    test('connectTimeout guides user to check VPN/proxy and suggests settings',
        () async {
      final decision = await runWithError(
        LlmTimeoutException(
          kind: LlmFailureKind.connectTimeout,
          phase: LlmRequestPhase.connecting,
          message: 'connect timeout',
          duration: const Duration(seconds: 12),
          host: 'api.example.com',
        ),
      );
      expect(decision.diagnosticCode, 'planner_request_failed');
      expect(decision.assistantMessage, contains('连接模型服务器超时'));
      expect(decision.assistantMessage, contains('VPN'));
      expect(decision.assistantMessage, isNot(contains('Future not completed')));
      expect(decision.providerState['failure_kind'], 'connectTimeout');
      expect(decision.providerState['suggests_settings_check'], isTrue);
    });

    test('offline error guides user to check airplane mode / Wi-Fi', () async {
      final decision = await runWithError(
        const LlmNetworkException(
          kind: LlmFailureKind.offline,
          phase: LlmRequestPhase.preflight,
        ),
      );
      expect(decision.diagnosticCode, 'planner_request_failed');
      expect(decision.assistantMessage, contains('未连接网络'));
      expect(decision.assistantMessage, contains('飞行模式'));
      expect(decision.providerState['suggests_settings_check'], isNull);
    });

    test('responseTimeout distinguishes connected slow model from offline',
        () async {
      final decision = await runWithError(
        LlmTimeoutException(
          kind: LlmFailureKind.responseTimeout,
          phase: LlmRequestPhase.waitingFirstByte,
          message: 'response timeout',
          duration: const Duration(seconds: 60),
          host: 'api.example.com',
        ),
      );
      expect(decision.assistantMessage, contains('已连接到模型服务器'));
      expect(decision.assistantMessage, contains('深度思考较慢'));
      expect(decision.assistantMessage, isNot(contains('Future not completed')));
    });

    test('HTTP 401 guides user to verify API Key in model settings', () async {
      final decision = await runWithError(
        const LlmNetworkException(
          kind: LlmFailureKind.authError,
          phase: LlmRequestPhase.responseBody,
          httpStatus: 401,
          serverMessage: 'Incorrect API key provided',
        ),
      );
      expect(decision.assistantMessage, contains('HTTP 401'));
      expect(decision.assistantMessage, contains('API Key'));
      expect(decision.assistantMessage, contains('Incorrect API key provided'));
      expect(decision.providerState['suggests_settings_check'], isTrue);
    });

    test('HTTP 503 clarifies server issue rather than local network', () async {
      final decision = await runWithError(
        const LlmNetworkException(
          kind: LlmFailureKind.serverError,
          phase: LlmRequestPhase.responseBody,
          httpStatus: 503,
        ),
      );
      expect(decision.assistantMessage, contains('HTTP 503'));
      expect(decision.assistantMessage, contains('通常不是本机网络问题'));
      expect(decision.providerState['suggests_settings_check'], isNull);
    });
  });

  group('Real-world chaos regressions (handshake drop, Responses streaming, abort)', () {
    test(
        'transient proxy HandshakeException (Connection terminated during handshake) retries and recovers',
        () async {
      var attempts = 0;
      final retries = <LlmRetryProgress>[];
      final llm = await _buildLlm(
        httpClient: FakeHttpClient(
          handler: (_) async {
            attempts += 1;
            if (attempts == 1) {
              throw const HandshakeException(
                'Connection terminated during handshake',
              );
            }
            return http.Response(
              jsonEncode({
                'choices': [
                  {
                    'message': {'role': 'assistant', 'content': '握手重连成功'}
                  }
                ],
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          },
        ),
      );

      final decision = await _runPlanner(llm, onRetryScheduled: retries.add);
      expect(attempts, 2);
      expect(retries, hasLength(1));
      expect(decision?.assistantMessage, '握手重连成功');
    });

    test(
        'OpenAiResponsesRuntime yields SSE deltas incrementally before EOF and detects max_output_tokens',
        () async {
      final streamController = StreamController<List<int>>();
      final client = FakeHttpClient(
        streamedHandler: (_) async => http.StreamedResponse(
          streamController.stream,
          200,
          headers: {'content-type': 'text/event-stream'},
        ),
      );
      final runtime = OpenAiResponsesRuntime(httpClient: client);
      final execution = await runtime.streamExecute(
        requestSpec: _responsesSpec(),
        runtimeConfig: const LLMConfig(
          apiKey: 'k',
          apiUrl: 'https://api.example.com/v1',
          model: 'gpt-test',
          apiStyle: ApiStyle.responses,
        ),
        idleTimeout: const Duration(seconds: 2),
      );

      final received = <StreamingMessageEvent>[];
      final firstDeltaArrived = Completer<void>();
      final sub = execution.events.listen((event) {
        received.add(event);
        if (event is StreamingContentBlockDeltaEvent &&
            !firstDeltaArrived.isCompleted) {
          firstDeltaArrived.complete();
        }
      });

      // Emit first delta WITHOUT closing the HTTP stream.
      streamController.add(utf8.encode(
        'data: {"type":"response.created","response":{"id":"resp_live_1","object":"response","status":"in_progress","created_at":1,"model":"gpt-test","output":[]}}\n\n'
        'data: {"type":"response.output_text.delta","output_index":0,"delta":"hello"}\n\n',
      ));

      // Must arrive immediately before EOF (regression against EOF buffering).
      await firstDeltaArrived.future.timeout(const Duration(seconds: 1));
      expect(
        received.whereType<StreamingContentBlockDeltaEvent>().single.value,
        'hello',
      );

      streamController.add(utf8.encode(
        'data: {"type":"response.incomplete","response":{"id":"resp_live_1","object":"response","status":"incomplete","incomplete_details":{"reason":"max_output_tokens"},"created_at":1,"model":"gpt-test","output":[]}}\n\n',
      ));
      await streamController.close();
      await sub.asFuture<void>();
      await sub.cancel();

      expect(execution.termination, ProtocolStreamTermination.outputLength);
    });

    test('abortTrigger cancels blackholed connecting handshake immediately',
        () async {
      final previousOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final accepted = <Socket>[];
      server.listen(accepted.add);
      addTearDown(() async {
        HttpOverrides.global = previousOverrides;
        for (final socket in accepted) {
          socket.destroy();
        }
        await server.close();
      });

      final abort = Completer<void>();
      final runtime = OpenAiResponsesRuntime(
        connectTimeout: const Duration(seconds: 10),
      );
      final sw = Stopwatch()..start();
      Timer(const Duration(milliseconds: 120), () {
        if (!abort.isCompleted) abort.complete();
      });

      Object? caught;
      try {
        await runtime.streamExecute(
          requestSpec: _responsesSpec(),
          runtimeConfig: LLMConfig(
            apiKey: 'k',
            apiUrl: 'https://127.0.0.1:${server.port}/v1',
            model: 'gpt-test',
            apiStyle: ApiStyle.responses,
          ),
          idleTimeout: const Duration(seconds: 10),
          abortTrigger: abort.future,
        );
      } catch (error) {
        caught = error;
      }
      sw.stop();

      expect(caught, isA<http.RequestAbortedException>());
      expect(sw.elapsed, lessThan(const Duration(seconds: 2)));
    });
  });
}

ResponsesRequestSpec _responsesSpec() {
  return const ResponsesRequestSpec(
    request: oai.CreateResponseRequest(
      model: 'gpt-test',
      input: oai.ResponseInput.text('hello'),
    ),
  );
}

Future<ConfigurableHttpLLM> _buildLlm({
  http.Client? httpClient,
  ProtocolRuntimeRegistry? runtimeRegistry,
}) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final repo = AppSettingsRepository(
    prefs,
    localDefaultsLoader: () async => const LlmLocalDefaults(
      defaultProviderId: 'test-provider',
      defaultModelId: 'gpt-test',
      providers: [
        LlmProviderConfig(
          id: 'test-provider',
          name: 'Test Provider',
          apiKey: 'test-key',
          baseUrl: 'https://api.example.com/v1/chat/completions',
          apiStyle: ApiStyle.chatCompletions,
          models: [
            LlmProviderModel(
              id: 'gpt-test',
              name: 'gpt-test',
            ),
          ],
        ),
      ],
    ),
  );
  return ConfigurableHttpLLM(
    settingsRepository: repo,
    httpClient: httpClient,
    runtimeRegistry: runtimeRegistry,
    retryDelayBuilder: (_) => Duration.zero,
  );
}

Future<ModelTurnDecision?> _runPlanner(
  ConfigurableHttpLLM llm, {
  void Function(LlmRetryProgress)? onRetryScheduled,
}) {
  return llm.planTurnDecision(
    carriers: const [SyntheticCarrier.user('测试')],
    activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
    currentTurnRunning: false,
    config: ChatConfig(systemPrompt: ''),
    availableTools: const [],
    onRetryScheduled: onRetryScheduled,
  );
}

class _ScriptedStreamRuntime extends ProtocolExecutionRuntime {
  _ScriptedStreamRuntime(this._factory);

  final ProtocolStreamExecutionResult Function() _factory;

  @override
  Future<ProtocolExecutionResult> execute({
    required ProtocolRequestSpec requestSpec,
    required LLMConfig runtimeConfig,
    required Duration timeout,
  }) {
    throw UnimplementedError();
  }

  @override
  Future<ProtocolStreamExecutionResult> streamExecute({
    required ProtocolRequestSpec requestSpec,
    required LLMConfig runtimeConfig,
    required Duration idleTimeout,
    Future<void>? abortTrigger,
  }) async {
    return _factory();
  }
}

extension<T> on Stream<T> {
  Stream<T> followedBy(Stream<T> next) async* {
    yield* this;
    yield* next;
  }
}
