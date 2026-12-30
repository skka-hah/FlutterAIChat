import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/models/agent/planner_tool_option.dart';
import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/models/llm/adapters/api_style_adapter.dart';
import 'package:ai_chat/models/llm/adapters/provider_capabilities.dart';
import 'package:ai_chat/models/llm/base_llm.dart';
import 'package:ai_chat/models/llm/configurable_http_llm.dart';
import 'package:ai_chat/models/llm/llm_cache_usage.dart';
import 'package:ai_chat/models/llm/llm_cache_strategy.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/models/llm/llm_request_purpose.dart';
import 'package:ai_chat/models/llm/llm_request_options.dart';
import 'package:ai_chat/models/llm/planner_invariant_validator.dart';
import 'package:ai_chat/models/llm/model_capability_override.dart';
import 'package:ai_chat/models/llm/model_features.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/agent/planner_tool_choice.dart';
import 'package:ai_chat/models/llm/adapters/sdk_anthropic_messages_adapter.dart';
import 'package:ai_chat/models/llm/adapters/sdk_chat_completions_adapter.dart';
import 'package:ai_chat/models/llm/adapters/sdk_responses_adapter.dart';
import 'package:ai_chat/models/llm/runtime/protocol_execution_runtime.dart';
import 'package:ai_chat/models/llm/runtime/protocol_request_spec.dart';
import 'package:ai_chat/models/llm/runtime/protocol_runtime_registry.dart';
import 'package:ai_chat/models/llm/streaming_decision_accumulator.dart';
import 'package:ai_chat/models/llm/streaming_message_event.dart';
import 'package:ai_chat/models/session/model_budget_profile.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/llm_local_defaults.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/llm_model_test_service.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/model_budget_registry.dart';
import 'package:ai_chat/services/session_summary_service.dart';
import 'package:ai_chat/utils/logger.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ApiProtocolResolver anthropic messages', () {
    test('anthropic messages endpoint resolves and appends correctly', () {
      const resolver = ApiProtocolResolver();

      expect(
        resolver.resolveStyle('https://anthropic.example/v1/messages'),
        ApiStyle.anthropicMessages,
      );
      expect(
        resolver
            .buildRequestUri(
              'https://anthropic.example',
              ApiStyle.anthropicMessages,
            )
            .toString(),
        'https://anthropic.example/v1/messages',
      );
    });

    test('rewrites an existing endpoint suffix to the selected api style', () {
      const resolver = ApiProtocolResolver();

      expect(
        resolver
            .buildRequestUri(
              'https://api.example.com/v1/messages',
              ApiStyle.responses,
            )
            .toString(),
        'https://api.example.com/v1/responses',
      );
      expect(
        resolver
            .buildRequestUri(
              'https://api.example.com/v1/responses',
              ApiStyle.chatCompletions,
            )
            .toString(),
        'https://api.example.com/v1/chat/completions',
      );
    });

    test('keeps anthropic endpoint stable when selected style already matches',
        () {
      const resolver = ApiProtocolResolver();

      expect(
        resolver
            .buildRequestUri(
              'https://api.example.com/v1/messages',
              ApiStyle.anthropicMessages,
            )
            .toString(),
        'https://api.example.com/v1/messages',
      );
    });
  });

  group('configured protocol over the real SDK request path', () {
    for (final style in ApiStyle.values) {
      for (final conflictingSuffix in [false, true]) {
        test(
            '${style.name} with ${conflictingSuffix ? 'another endpoint' : 'a generic prefix'}',
            () {
          return HttpOverrides.runWithHttpOverrides(() async {
            final requests = <({
              String method,
              String path,
              String? bearer,
              String? anthropicKey,
              Map<String, dynamic> payload,
            })>[];
            final server =
                await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
            addTearDown(() => server.close(force: true));
            final probeClient = http.Client();
            addTearDown(probeClient.close);
            server.listen((request) async {
              final payload =
                  jsonDecode(await utf8.decoder.bind(request).join())
                      as Map<String, dynamic>;
              requests.add((
                method: request.method,
                path: request.uri.path,
                bearer: request.headers.value('authorization'),
                anthropicKey: request.headers.value('x-api-key'),
                payload: payload,
              ));
              request.response.headers.contentType = ContentType.json;
              request.response.write(jsonEncode(_loopbackResponse(style)));
              await request.response.close();
            });
            const prefix = '/gateway/tenant/v1';
            final otherSuffix = style == ApiStyle.responses
                ? '/chat/completions/'
                : '/responses/';
            final endpoint =
                'http://127.0.0.1:${server.port}$prefix${conflictingSuffix ? otherSuffix : '/'}';
            final expectedPath = prefix +
                switch (style) {
                  ApiStyle.chatCompletions => '/chat/completions',
                  ApiStyle.responses => '/responses',
                  ApiStyle.anthropicMessages => '/messages',
                };
            const model =
                LlmProviderModel(id: 'fixture-model', name: 'Fixture');
            final runtime = LLMConfig(
              apiUrl: endpoint,
              apiKey: 'loopback-test',
              model: model.id,
              apiStyle: style,
            );
            final llm = await _buildLlm(
              baseUrl: endpoint,
              mainFlowNetworkRetryAttempts: 1,
            );
            final config = ChatConfig(
              systemPrompt: '',
              runtimeConfigOverride: runtime,
              sideRuntimeConfigOverride: runtime,
            );
            await expectLater(
              llm.planTurnDecision(
                carriers: const [SyntheticCarrier.user('Synthetic prompt')],
                activeApiStyle: (style == ApiStyle.responses
                        ? ApiStyle.chatCompletions
                        : ApiStyle.responses)
                    .toChatTurnProviderStyle(),
                currentTurnRunning: true,
                config: config,
                availableTools: const [],
              ),
              throwsA(isA<InconsistentProviderStateError>()),
            );
            expect(requests, isEmpty);
            final decision = await llm.planTurnDecision(
              carriers: const [SyntheticCarrier.user('Synthetic prompt')],
              activeApiStyle: style.toChatTurnProviderStyle(),
              currentTurnRunning: true,
              config: config,
              availableTools: const [],
            );
            expect(decision?.assistantMessage, 'pong');
            expect(
                await llm.summarizeConversationWithConfig(
                  [
                    ChatMessage(
                        text: 'Synthetic history', role: MessageRole.user)
                  ],
                  config: config,
                ),
                'pong');
            expect(
                await llm.processWebpageContentWithConfig(
                  webpageContent: 'Synthetic page excerpt',
                  prompt: 'Extract the answer',
                  config: config,
                ),
                'pong');
            expect(
                await LlmModelTestService(httpClient: probeClient).testModel(
                  provider: LlmProviderConfig(
                    id: 'loopback',
                    name: 'Loopback',
                    apiKey: runtime.apiKey,
                    baseUrl: endpoint,
                    apiStyle: style,
                    models: const [model],
                  ),
                  model: model,
                ),
                'pong');

            expect(requests.map((r) => r.method), everyElement('POST'));
            expect(requests.map((r) => r.path), List.filled(4, expectedPath));
            if (style == ApiStyle.anthropicMessages) {
              final summarySystem = requests[1].payload['system'] as List;
              expect(summarySystem.single,
                  containsPair('cache_control', {'type': 'ephemeral'}));
            }
            for (final request in requests) {
              final anthropic = style == ApiStyle.anthropicMessages;
              expect(
                  request.bearer, anthropic ? isNull : 'Bearer loopback-test');
              expect(
                  request.anthropicKey, anthropic ? 'loopback-test' : isNull);
              expect(request.payload['model'], model.id);
              expect(
                  request.payload.keys,
                  contains(
                    style == ApiStyle.responses ? 'input' : 'messages',
                  ));
              expect(request.payload['tools'], isNull);
            }
          }, _LoopbackHttpOverrides());
        });
      }
    }
  });

  group('ConfigurableHttpLLM.planTurnDecision', () {
    for (final beforeHeaders in [true, false]) {
      test(
          'stop releases the planner while waiting for '
          '${beforeHeaders ? 'headers' : 'a stalled SSE body'} and ignores late data',
          () async {
        final blocked = Completer<void>();
        final release = Completer<void>();
        final events = <StreamingMessageEvent>[];
        final retries = <LlmRetryProgress>[];
        Stream<List<int>> body() async* {
          yield utf8.encode(
            'data: {"id":"old","choices":[{"delta":{"content":"partial"}}]}\n\n',
          );
          blocked.complete();
          await release.future;
          yield utf8.encode(
            'data: {"id":"old","choices":[{"delta":{"content":"late"}}]}\n\n'
            'data: [DONE]\n\n',
          );
        }

        final client = _RecordingHttpClient(handler: (_) async {
          if (beforeHeaders) {
            blocked.complete();
            await release.future;
            throw TimeoutException('late failure');
          }
          return http.StreamedResponse(
            body(),
            200,
            headers: {'content-type': 'text/event-stream'},
          );
        });
        final llm = await _buildLlm(
          baseUrl: 'https://planner.example/v1/chat/completions',
          httpClient: client,
          retryDelayBuilder: (_) => Duration.zero,
        );
        final manager = AgentRunManager();
        final run = manager.start(
          groupId: 7,
          execute: (run) async {
            run.beginPlannerRequest();
            final decision = await llm.planTurnDecision(
              carriers: const [SyntheticCarrier.user('继续')],
              activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
              currentTurnRunning: true,
              config: ChatConfig(
                systemPrompt: '',
                run: run,
                onPlannerRuntimeStream: events.add,
              ),
              availableTools: const [],
              onRetryScheduled: retries.add,
            );
            expect(decision, isNull);
            run.endPlannerRequest();
            return AgentRunOutcome.cancelled;
          },
        )!;
        await blocked.future.timeout(const Duration(seconds: 3));
        final countAtStop = events.length;
        try {
          expect(manager.cancel(run.runId), isTrue);
          expect(await run.done.timeout(const Duration(milliseconds: 500)),
              AgentRunOutcome.cancelled);
          expect(manager.mainTurnForGroup(7), isNull);
          expect(client.abortTrigger, isNotNull);
          await client.abortTrigger!.timeout(const Duration(milliseconds: 500));
        } finally {
          release.complete();
        }
        await pumpEventQueue();
        expect(events, hasLength(countAtStop));
        expect(retries, isEmpty);
      });
    }

    test('steer cancels a stalled stream without accepting its partial answer',
        () async {
      final events = StreamController<StreamingMessageEvent>();
      addTearDown(events.close);
      final runtime = _CountingRuntime(
        streamResult: ProtocolStreamExecutionResult(events: events.stream),
      );
      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1/chat/completions',
        runtimeRegistry: ProtocolRuntimeRegistry(
          runtimes: {
            ApiStyle.chatCompletions: runtime,
            ApiStyle.responses: _CountingRuntime(),
            ApiStyle.anthropicMessages: _CountingRuntime(),
          },
        ),
      );
      final run = AgentRunManager().start(
        groupId: 7,
        execute: (run) async {
          final planner = run.beginPlannerRequest();
          final decision = await llm.planTurnDecision(
            carriers: const [SyntheticCarrier.user('继续')],
            activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
            currentTurnRunning: true,
            config: ChatConfig(
              systemPrompt: '',
              run: run,
              onPlannerRuntimeStream: (_) => planner.interrupt(),
            ),
            availableTools: const [],
          );
          expect(decision, isNull);
          expect(events.hasListener, isFalse);
          expect(run.isCancellationRequested, isFalse);
          run.endPlannerRequest();
          return AgentRunOutcome.completed;
        },
      )!;
      events.add(const StreamingContentBlockDeltaEvent(
        messageId: 'old',
        contentBlockId: 'old-text',
        deltaType: StreamingContentDeltaType.text,
        value: '草稿内容',
      ));
      expect(await run.done.timeout(const Duration(seconds: 3)),
          AgentRunOutcome.completed);
      expect(runtime.streamExecuteCalls, 1);
    });

    test('rejects empty API key before sending planner request', () async {
      final client = _RecordingHttpClient(
        handler: (request) => http.Response('{}', 200),
      );
      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1/chat/completions',
        httpClient: client,
        apiKey: '',
      );

      expect(
        () => llm.planTurnDecision(
          carriers: [
            SyntheticCarrier.user('继续'),
          ],
          activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
          currentTurnRunning: false,
          config: ChatConfig(systemPrompt: ''),
          availableTools: const [],
        ),
        throwsA(isA<Exception>()),
      );
      expect(client.lastRequest, isNull);
    });

    test('returns null when planner response body is empty', () async {
      final client = _RecordingHttpClient(
        handler: (request) => http.Response('', 200),
      );
      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1/chat/completions',
        httpClient: client,
      );

      final decision = await llm.planTurnDecision(
        carriers: [
          SyntheticCarrier.user('继续'),
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
        config: ChatConfig(systemPrompt: ''),
        availableTools: const [],
      );

      expect(decision, isNull);
    });

    test('returns null when planner response payload is not an object',
        () async {
      final client = _RecordingHttpClient(
        handler: (request) => http.Response(
          jsonEncode([
            {'type': 'message', 'content': 'unexpected'},
          ]),
          200,
          headers: {'content-type': 'application/json'},
        ),
      );
      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1/chat/completions',
        httpClient: client,
      );

      final decision = await llm.planTurnDecision(
        carriers: [
          SyntheticCarrier.user('继续'),
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
        config: ChatConfig(systemPrompt: ''),
        availableTools: const [],
      );

      expect(decision, isNull);
    });

    test('planner streaming is gated by provider capabilities', () async {
      final runtime = _CountingRuntime(
        executeResult: const ProtocolExecutionResult(
          rawResponseJson: {
            'choices': [
              {
                'message': {
                  'role': 'assistant',
                  'content': 'non-stream response',
                },
              },
            ],
          },
        ),
      );
      final adapter = _FakeAdapter(
        style: ApiStyle.chatCompletions,
        capabilities: const ProviderCapabilities(
          supportsPlannerStreaming: false,
          supportsParallelToolCalls: true,
          supportsImageInput: false,
          supportsPreUploadedFiles: false,
          supportsInlineBase64Images: false,
          supportsRemoteImageUrl: false,
        ),
      );
      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1/chat/completions',
        runtimeRegistry: ProtocolRuntimeRegistry(
          runtimes: {
            ApiStyle.chatCompletions: runtime,
            ApiStyle.responses: _CountingRuntime(),
            ApiStyle.anthropicMessages: _CountingRuntime(),
          },
        ),
        adapters: {
          ApiStyle.chatCompletions: adapter,
          ApiStyle.responses: const SdkResponsesAdapter(),
          ApiStyle.anthropicMessages: const SdkAnthropicMessagesAdapter(),
        },
      );

      final decision = await llm.planTurnDecision(
        carriers: [SyntheticCarrier.user('继续')],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
        config: ChatConfig(systemPrompt: ''),
        availableTools: const [],
      );

      expect(runtime.executeCalls, 1);
      expect(runtime.streamExecuteCalls, 0);
      expect(decision?.assistantMessage, 'non-stream response');
      expect(adapter.parseDecisionCalls, 1);
    });

    test('planner request uses runtime config override model and endpoint',
        () async {
      final client = _RecordingHttpClient(
        handler: (request) => http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {
                  'role': 'assistant',
                  'content': 'override planner response',
                },
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        ),
      );
      final llm = await _buildLlm(
        baseUrl: 'https://global.example/v1/chat/completions',
        modelId: 'global-model',
        httpClient: client,
      );

      final decision = await llm.planTurnDecision(
        carriers: [SyntheticCarrier.user('继续')],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
        config: ChatConfig(
          systemPrompt: '',
          runtimeConfigOverride: const LLMConfig(
            apiKey: 'override-key',
            apiUrl: 'https://override.example/v1/chat/completions',
            model: 'override-model',
            apiStyle: ApiStyle.chatCompletions,
          ),
        ),
        availableTools: const [],
      );

      expect(client.lastRequest?.url.host, 'override.example');
      expect(client.lastRequestBody?['model'], 'override-model');
      expect(decision?.modelName, 'override-model');
    });

    test('planner fallback json is parsed through adapter contract', () async {
      final runtime = _CountingRuntime(
        streamResult: ProtocolStreamExecutionResult(
          events: const Stream.empty(),
          nonStreamingFallbackJson: {
            'choices': [
              {
                'message': {
                  'role': 'assistant',
                  'content': 'fallback response',
                },
              },
            ],
          },
        ),
      );
      final adapter = _FakeAdapter(
        style: ApiStyle.chatCompletions,
        capabilities: const ProviderCapabilities(
          supportsPlannerStreaming: true,
          supportsParallelToolCalls: true,
          supportsImageInput: false,
          supportsPreUploadedFiles: false,
          supportsInlineBase64Images: false,
          supportsRemoteImageUrl: false,
        ),
      );
      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1/chat/completions',
        runtimeRegistry: ProtocolRuntimeRegistry(
          runtimes: {
            ApiStyle.chatCompletions: runtime,
            ApiStyle.responses: _CountingRuntime(),
            ApiStyle.anthropicMessages: _CountingRuntime(),
          },
        ),
        adapters: {
          ApiStyle.chatCompletions: adapter,
          ApiStyle.responses: const SdkResponsesAdapter(),
          ApiStyle.anthropicMessages: const SdkAnthropicMessagesAdapter(),
        },
      );

      final decision = await llm.planTurnDecision(
        carriers: [SyntheticCarrier.user('继续')],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
        config: ChatConfig(systemPrompt: ''),
        availableTools: const [],
      );

      expect(runtime.executeCalls, 0);
      expect(runtime.streamExecuteCalls, 1);
      expect(adapter.parseDecisionCalls, 1);
      expect(decision?.assistantMessage, 'fallback response');
    });

    test('planner applies model effort and suppresses unsupported tools',
        () async {
      final client = _RecordingHttpClient(
        handler: (_) => http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {'role': 'assistant', 'content': 'Hello'}
              }
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        ),
      );
      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1/chat/completions',
        httpClient: client,
      );
      await llm.planTurnDecision(
        carriers: const [SyntheticCarrier.user('Hello')],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
        config: ChatConfig(
          systemPrompt: '',
          runtimeConfigOverride: const LLMConfig(
            apiKey: 'test',
            apiUrl: 'https://planner.example/v1/chat/completions',
            model: 'deepseek-v4-pro',
            apiStyle: ApiStyle.chatCompletions,
            modelSettings: LlmProviderModel(
              id: 'deepseek-v4-pro',
              name: '',
              reasoningEffort: 'max',
              capabilityOverride: ModelCapabilityOverride(
                features: ModelFeatures(tools: false),
              ),
            ),
          ),
        ),
        availableTools: const [
          PlannerToolOption(name: 'read', description: 'Read', inputSchema: {}),
        ],
      );
      expect(client.lastRequestBody?['reasoning_effort'], 'max');
      expect(client.lastRequestBody?.containsKey('tools'), isFalse);
    });

    test('session effort overrides the model default, including auto',
        () async {
      for (final effort in ['high', 'auto']) {
        final client = _RecordingHttpClient(
          handler: (_) => http.Response(
              jsonEncode({
                'choices': [
                  {
                    'message': {'role': 'assistant', 'content': 'Hello'}
                  }
                ],
              }),
              200,
              headers: {'content-type': 'application/json'}),
        );
        final llm = await _buildLlm(
          baseUrl: 'https://planner.example/v1/chat/completions',
          httpClient: client,
        );
        await llm.planTurnDecision(
          carriers: const [SyntheticCarrier.user('Hello')],
          activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
          currentTurnRunning: false,
          config: ChatConfig(
            systemPrompt: '',
            runtimeConfigOverride: LLMConfig(
              apiKey: 'test',
              apiUrl: 'https://planner.example/v1/chat/completions',
              model: 'custom-model',
              apiStyle: ApiStyle.chatCompletions,
              modelSettings: const LlmProviderModel(
                  id: 'custom-model', name: '', reasoningEffort: 'low'),
              sessionReasoningEffort: effort,
            ),
          ),
          availableTools: const [],
        );
        expect(client.lastRequestBody?['reasoning_effort'],
            effort == 'auto' ? isNull : effort);
      }
    });

    test('anthropic streaming planner assembles completed tool call decision',
        () async {
      final client = _RecordingHttpClient(
        handler: (request) => http.Response(
          'event: content_block_start\n'
          'data: {"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"toolu_1","name":"write_file"}}\n\n'
          'event: content_block_delta\n'
          'data: {"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"{\\"path\\":\\"a.txt\\","}}\n\n'
          'event: content_block_delta\n'
          'data: {"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"\\"content\\":\\"hello\\"}"}}\n\n'
          'event: content_block_stop\n'
          'data: {"type":"content_block_stop","index":0}\n\n'
          'data: [DONE]\n',
          200,
          headers: {'content-type': 'text/event-stream'},
        ),
      );
      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/anthropic/v1/messages',
        httpClient: client,
      );

      final decision = await llm.planTurnDecision(
        carriers: [
          SyntheticCarrier.user('请写文件'),
        ],
        activeApiStyle: ChatTurnProviderStyle.anthropicMessages,
        currentTurnRunning: false,
        config: ChatConfig(systemPrompt: ''),
        availableTools: const [
          PlannerToolOption(
            name: 'write_file',
            description: '写文件',
            inputSchema: {
              'type': 'object',
              'properties': {
                'path': {'type': 'string'},
                'content': {'type': 'string'},
              },
              'required': ['path', 'content'],
            },
          ),
        ],
      );

      expect(client.lastRequestBody?['stream'], isTrue);
      expect(client.lastRequestBody?.containsKey('thinking'), isFalse);
      expect(decision, isNotNull);
      expect(decision!.toolCalls, hasLength(1));
      expect(decision.toolCalls.single.providerCallId, 'toolu_1');
      expect(decision.toolCalls.single.toolName, 'write_file');
      expect(
        decision.toolCalls.single.arguments,
        {
          'path': 'a.txt',
          'content': 'hello',
        },
      );
      expect(
        decision.providerState['content_blocks'],
        [
          {
            'type': 'tool_use',
            'id': 'toolu_1',
            'name': 'write_file',
            'input': {
              'path': 'a.txt',
              'content': 'hello',
            },
          },
        ],
      );
      expect(decision.providerStyle, ChatTurnProviderStyle.anthropicMessages);
      expect(decision.modelName, 'gpt-5.4');
      expect(decision.isTerminal, isFalse);
    });

    test('anthropic streaming planner keeps decision on incomplete tool args',
        () async {
      final client = _RecordingHttpClient(
        handler: (request) => http.StreamedResponse(
          Stream<List<int>>.fromIterable([
            utf8.encode(
              'event: content_block_delta\n'
              'data: {"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"先分析"}}\n\n'
              'event: content_block_start\n'
              'data: {"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"toolu_1","name":"write_file"}}\n\n'
              'event: content_block_delta\n'
              'data: {"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"{\\"path\\":"}}\n\n'
              'event: content_block_stop\n'
              'data: {"type":"content_block_stop","index":0}\n\n'
              'data: [DONE]\n',
            ),
          ]),
          200,
          headers: {'content-type': 'text/event-stream; charset=utf-8'},
        ),
      );
      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/anthropic/v1/messages',
        httpClient: client,
      );

      final decision = await llm.planTurnDecision(
        carriers: [
          SyntheticCarrier.user('请写文件'),
        ],
        activeApiStyle: ChatTurnProviderStyle.anthropicMessages,
        currentTurnRunning: false,
        config: ChatConfig(systemPrompt: ''),
        availableTools: const [
          PlannerToolOption(
            name: 'write_file',
            description: '写文件',
            inputSchema: {
              'type': 'object',
              'properties': {
                'path': {'type': 'string'},
              },
              'required': ['path'],
            },
          ),
        ],
      );

      expect(client.lastRequestBody?['stream'], isTrue);
      expect(decision, isNotNull);
      expect(decision!.toolCalls, isEmpty);
      expect(decision.visibleReasoning, '先分析');
    });

    test(
        'anthropic streaming planner keeps decision when tool args end with trailing garbage',
        () async {
      final client = _RecordingHttpClient(
        handler: (request) => http.StreamedResponse(
          Stream<List<int>>.fromIterable([
            utf8.encode(
              'event: content_block_delta\n'
              'data: {"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"先分析"}}\n\n'
              'event: content_block_start\n'
              'data: {"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"toolu_1","name":"create_visualization"}}\n\n'
              'event: content_block_delta\n'
              'data: {"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"{\\"id\\":\\"china-food-ranking\\",\\"type\\":\\"html\\",\\"title\\":\\"中国美食排行\\",\\"source\\":\\"<div>ok</div>\\"}"}}\n\n'
              'event: content_block_delta\n'
              'data: {"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"<unexpected-tail>"}}\n\n'
              'event: content_block_stop\n'
              'data: {"type":"content_block_stop","index":0}\n\n'
              'data: [DONE]\n',
            ),
          ]),
          200,
          headers: {'content-type': 'text/event-stream; charset=utf-8'},
        ),
      );
      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/anthropic/v1/messages',
        httpClient: client,
      );

      final decision = await llm.planTurnDecision(
        carriers: [
          SyntheticCarrier.user('请创建美食页面'),
        ],
        activeApiStyle: ChatTurnProviderStyle.anthropicMessages,
        currentTurnRunning: false,
        config: ChatConfig(systemPrompt: ''),
        availableTools: const [
          PlannerToolOption(
            name: 'create_visualization',
            description: '创建 artifact',
            inputSchema: {
              'type': 'object',
              'properties': {
                'id': {'type': 'string'},
                'type': {'type': 'string'},
                'title': {'type': 'string'},
                'source': {'type': 'string'},
              },
              'required': ['id', 'type', 'title', 'source'],
            },
          ),
        ],
      );

      expect(client.lastRequestBody?['stream'], isTrue);
      expect(decision, isNotNull);
      expect(decision!.toolCalls, isEmpty);
      expect(decision.visibleReasoning, '先分析');
    });

    test('anthropic streaming planner should tolerate ping keepalive chunks',
        () async {
      final client = _RecordingHttpClient(
        handler: (request) => http.StreamedResponse(
          (() async* {
            yield utf8.encode(
              'event: content_block_delta\n'
              'data: {"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"先分析"}}\n\n',
            );
            await Future<void>.delayed(const Duration(milliseconds: 10));
            yield utf8.encode('event: ping\ndata: {"type":"ping"}\n\n');
            await Future<void>.delayed(const Duration(milliseconds: 10));
            yield utf8.encode('event: ping\ndata: {"type":"ping"}\n\n');
            await Future<void>.delayed(const Duration(milliseconds: 10));
            yield utf8.encode(
              'event: content_block_start\n'
              'data: {"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"toolu_1","name":"create_visualization"}}\n\n',
            );
            yield utf8.encode(
              'event: content_block_delta\n'
              'data: {"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"{\\"id\\":\\"demo\\",\\"type\\":\\"html\\",\\"title\\":\\"Demo\\",\\"source\\":\\"<div>ok</div>\\"}"}}\n\n',
            );
            yield utf8.encode(
              'event: content_block_stop\n'
              'data: {"type":"content_block_stop","index":0}\n\n',
            );
            yield utf8.encode('data: [DONE]\n');
          })(),
          200,
          headers: {'content-type': 'text/event-stream; charset=utf-8'},
        ),
      );
      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/anthropic/v1/messages',
        httpClient: client,
        plannerStreamIdleTimeout: const Duration(milliseconds: 20),
        plannerStreamOverallTimeout: const Duration(seconds: 1),
      );

      final decision = await llm.planTurnDecision(
        carriers: [
          SyntheticCarrier.user('请创建 artifact'),
        ],
        activeApiStyle: ChatTurnProviderStyle.anthropicMessages,
        currentTurnRunning: false,
        config: ChatConfig(systemPrompt: ''),
        availableTools: const [
          PlannerToolOption(
            name: 'create_visualization',
            description: '创建 artifact',
            inputSchema: {
              'type': 'object',
              'properties': {
                'id': {'type': 'string'},
                'type': {'type': 'string'},
                'title': {'type': 'string'},
                'source': {'type': 'string'},
              },
              'required': ['id', 'type', 'title', 'source'],
            },
          ),
        ],
      );

      expect(decision, isNotNull);
      expect(decision!.toolCalls, hasLength(1));
      expect(decision.toolCalls.single.toolName, 'create_visualization');
    });

    test('anthropic streaming planner assembles terminal assistant decision',
        () async {
      final client = _RecordingHttpClient(
        handler: (request) => http.StreamedResponse(
          Stream<List<int>>.fromIterable([
            utf8.encode(
              'event: content_block_delta\n'
              'data: {"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"先分析"}}\n\n',
            ),
            utf8.encode(
              'event: content_block_delta\n'
              'data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"最终"}}\n\n',
            ),
            utf8.encode(
              'event: content_block_delta\n'
              'data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"答案"}}\n\n',
            ),
            utf8.encode('data: [DONE]\n'),
          ]),
          200,
          headers: {'content-type': 'text/event-stream; charset=utf-8'},
        ),
      );
      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/anthropic/v1/messages',
        httpClient: client,
      );

      final decision = await llm.planTurnDecision(
        carriers: [
          SyntheticCarrier.user('直接回答'),
        ],
        activeApiStyle: ChatTurnProviderStyle.anthropicMessages,
        currentTurnRunning: false,
        config: ChatConfig(systemPrompt: ''),
        availableTools: const [],
      );

      expect(client.lastRequestBody?['stream'], isTrue);
      expect(decision, isNotNull);
      expect(decision!.toolCalls, isEmpty);
      expect(decision.assistantMessage, '最终答案');
      expect(decision.visibleReasoning, '先分析');
      expect(decision.isTerminal, isTrue);
    });

    test(
        'chat completions streaming planner assembles completed tool call decision',
        () async {
      final firstChunk = jsonEncode({
        'id': 'chatcmpl_stream',
        'choices': [
          {
            'delta': {
              'tool_calls': [
                {
                  'index': 0,
                  'id': 'call_1',
                  'type': 'function',
                  'function': {
                    'name': 'search_chat_history',
                    'arguments': '{"query":"数据',
                  },
                },
              ],
            },
          },
        ],
      });
      final secondChunk = jsonEncode({
        'id': 'chatcmpl_stream',
        'choices': [
          {
            'finish_reason': 'tool_calls',
            'delta': {
              'tool_calls': [
                {
                  'index': 0,
                  'id': 'call_1',
                  'type': 'function',
                  'function': {
                    'arguments': '库版本"}',
                  },
                },
              ],
            },
          },
        ],
      });
      final client = _RecordingHttpClient(
        handler: (request) => http.StreamedResponse(
          Stream<List<int>>.fromIterable([
            utf8.encode('data: $firstChunk\n\n'),
            utf8.encode('data: $secondChunk\n\n'),
            utf8.encode('data: [DONE]\n'),
          ]),
          200,
          headers: {'content-type': 'text/event-stream; charset=utf-8'},
        ),
      );
      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1/chat/completions',
        httpClient: client,
      );

      final decision = await llm.planTurnDecision(
        carriers: [
          SyntheticCarrier.user('查数据库版本'),
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
        config: ChatConfig(systemPrompt: ''),
        availableTools: const [
          PlannerToolOption(
            name: 'search_chat_history',
            description: '搜索聊天历史',
            inputSchema: {
              'type': 'object',
              'properties': {
                'query': {'type': 'string'},
              },
              'required': ['query'],
            },
          ),
        ],
      );

      expect(client.lastRequestBody?['stream'], isTrue);
      expect(client.lastRequestBody, isNot(contains('prompt_cache_retention')));
      expect(decision, isNotNull);
      expect(decision!.toolCalls, hasLength(1));
      expect(decision.toolCalls.single.providerCallId, 'call_1');
      expect(decision.toolCalls.single.toolName, 'search_chat_history');
      expect(
        decision.toolCalls.single.arguments,
        {
          'query': '数据库版本',
        },
      );
      expect(
        decision.providerStyle,
        ChatTurnProviderStyle.openaiChatCompletions,
      );
      expect(decision.modelName, 'gpt-5.4');
      expect(decision.isTerminal, isFalse);
    });

    test('responses streaming planner assembles completed tool call decision',
        () async {
      final addedChunk = jsonEncode({
        'type': 'response.output_item.added',
        'output_index': 0,
        'response': {'id': 'resp_stream'},
        'item': {
          'type': 'function_call',
          'call_id': 'fc_1',
          'name': 'web_search',
        },
      });
      final firstArgsChunk = jsonEncode({
        'type': 'response.function_call_arguments.delta',
        'output_index': 0,
        'response': {'id': 'resp_stream'},
        'call_id': 'fc_1',
        'name': 'web_search',
        'delta': '{"query":"OpenAI',
      });
      final secondArgsChunk = jsonEncode({
        'type': 'response.function_call_arguments.delta',
        'output_index': 0,
        'response': {'id': 'resp_stream'},
        'call_id': 'fc_1',
        'name': 'web_search',
        'delta': ' 最新发布"}',
      });
      final doneChunk = jsonEncode({
        'type': 'response.function_call_arguments.done',
        'output_index': 0,
        'response': {'id': 'resp_stream'},
        'call_id': 'fc_1',
        'name': 'web_search',
      });
      final client = _RecordingHttpClient(
        handler: (request) => http.StreamedResponse(
          Stream<List<int>>.fromIterable([
            utf8.encode('data: $addedChunk\n\n'),
            utf8.encode('data: $firstArgsChunk\n\n'),
            utf8.encode('data: $secondArgsChunk\n\n'),
            utf8.encode('data: $doneChunk\n\n'),
            utf8.encode('data: [DONE]\n'),
          ]),
          200,
          headers: {'content-type': 'text/event-stream; charset=utf-8'},
        ),
      );
      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1',
        httpClient: client,
      );

      final decision = await llm.planTurnDecision(
        carriers: [
          SyntheticCarrier.user('帮我查 OpenAI 最新发布'),
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiResponses,
        currentTurnRunning: false,
        config: ChatConfig(systemPrompt: ''),
        availableTools: const [
          PlannerToolOption(
            name: 'web_search',
            description: '联网搜索',
            inputSchema: {
              'type': 'object',
              'properties': {
                'query': {'type': 'string'},
              },
              'required': ['query'],
            },
          ),
        ],
      );

      expect(client.lastRequestBody?['stream'], isTrue);
      expect(decision, isNotNull);
      expect(decision!.toolCalls, hasLength(1));
      expect(decision.toolCalls.single.providerCallId, 'fc_1');
      expect(decision.toolCalls.single.toolName, 'web_search');
      expect(
        decision.toolCalls.single.arguments,
        {
          'query': 'OpenAI 最新发布',
        },
      );
      expect(decision.providerStyle, ChatTurnProviderStyle.openaiResponses);
      expect(decision.modelName, 'gpt-5.4');
      expect(
          decision.providerState, containsPair('response_id', 'resp_stream'));
      expect(decision.isTerminal, isFalse);
    });

    test('records trace events for non-stream planner requests', () async {
      final collected = <Map<String, dynamic>>[];
      final runtime = _CountingRuntime(
        executeResult: const ProtocolExecutionResult(
          rawResponseJson: {
            'choices': [
              {
                'message': {
                  'role': 'assistant',
                  'content': '直接回答',
                },
              },
            ],
          },
          cacheUsage: LlmCacheUsage(
            inputTokens: 12,
            outputTokens: 4,
            cachedInputTokens: 8,
            rawUsage: {
              'input_tokens': 12,
            },
          ),
        ),
      );
      final adapter = _FakeAdapter(
        style: ApiStyle.chatCompletions,
        capabilities: const ProviderCapabilities(
          supportsPlannerStreaming: false,
          supportsParallelToolCalls: true,
          supportsImageInput: false,
          supportsPreUploadedFiles: false,
          supportsInlineBase64Images: false,
          supportsRemoteImageUrl: false,
        ),
      );
      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1/chat/completions',
        runtimeRegistry: ProtocolRuntimeRegistry(
          runtimes: {
            ApiStyle.chatCompletions: runtime,
            ApiStyle.responses: _CountingRuntime(),
            ApiStyle.anthropicMessages: _CountingRuntime(),
          },
        ),
        adapters: {
          ApiStyle.chatCompletions: adapter,
          ApiStyle.responses: const SdkResponsesAdapter(),
          ApiStyle.anthropicMessages: const SdkAnthropicMessagesAdapter(),
        },
        traceEmitter: (tag, message, {level = LogLevel.info, data}) {
          collected.add({
            'tag': tag,
            'message': message,
            'level': level.name,
            if (data != null) 'data': data,
          });
        },
      );

      final decision = await llm.planTurnDecision(
        carriers: [
          SyntheticCarrier.user('直接回答'),
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
        config: ChatConfig(systemPrompt: ''),
        availableTools: const [],
      );

      expect(decision, isNotNull);
      final done = collected.lastWhere(
        (entry) => entry['message'] == 'llm.request.done',
      );
      expect(done['data'], containsPair('cachedInputTokens', 8));
      expect(done['data'], containsPair('usageKeys', ['input_tokens']));
      expect(done['data'], containsPair('rawUsage', {'input_tokens': 12}));
    });

    test('responses planner emits cache hints by default', () async {
      final adapter = _NonStreamingResponsesAdapter();
      final runtime = _CountingRuntime(
        executeResult: const ProtocolExecutionResult(
          rawResponseJson: {
            'output': [
              {
                'type': 'message',
                'role': 'assistant',
                'content': [
                  {
                    'type': 'output_text',
                    'text': 'ok',
                  },
                ],
              },
            ],
          },
        ),
      );
      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/responses',
        runtimeRegistry: ProtocolRuntimeRegistry(
          runtimes: {
            ApiStyle.responses: runtime,
            ApiStyle.chatCompletions: _CountingRuntime(),
            ApiStyle.anthropicMessages: _CountingRuntime(),
          },
        ),
        adapters: {
          ApiStyle.responses: adapter,
          ApiStyle.chatCompletions: const SdkChatCompletionsAdapter(),
          ApiStyle.anthropicMessages: const SdkAnthropicMessagesAdapter(),
        },
      );

      await llm.planTurnDecision(
        carriers: [SyntheticCarrier.user('继续')],
        activeApiStyle: ChatTurnProviderStyle.openaiResponses,
        currentTurnRunning: false,
        config: ChatConfig(systemPrompt: ''),
        availableTools: const [],
      );

      final spec = runtime.lastExecuteRequestSpec as JsonProtocolRequestSpec;
      expect(spec.payload['prompt_cache_retention'], 'in_memory');
    });

    test('trace start records cache hint metadata for responses planner',
        () async {
      final collected = <Map<String, dynamic>>[];
      final adapter = _NonStreamingResponsesAdapter();
      final runtime = _CountingRuntime(
        executeResult: const ProtocolExecutionResult(
          rawResponseJson: {
            'output': [
              {
                'type': 'message',
                'role': 'assistant',
                'content': [
                  {
                    'type': 'output_text',
                    'text': 'ok',
                  },
                ],
              },
            ],
          },
        ),
      );
      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/responses',
        runtimeRegistry: ProtocolRuntimeRegistry(
          runtimes: {
            ApiStyle.responses: runtime,
            ApiStyle.chatCompletions: _CountingRuntime(),
            ApiStyle.anthropicMessages: _CountingRuntime(),
          },
        ),
        adapters: {
          ApiStyle.responses: adapter,
          ApiStyle.chatCompletions: const SdkChatCompletionsAdapter(),
          ApiStyle.anthropicMessages: const SdkAnthropicMessagesAdapter(),
        },
        traceEmitter: (tag, message, {level = LogLevel.info, data}) {
          collected.add({
            'tag': tag,
            'message': message,
            'level': level.name,
            if (data != null) 'data': data,
          });
        },
      );

      await llm.planTurnDecision(
        carriers: [SyntheticCarrier.user('继续')],
        activeApiStyle: ChatTurnProviderStyle.openaiResponses,
        currentTurnRunning: false,
        config: ChatConfig(systemPrompt: ''),
        availableTools: const [],
      );

      final start = collected.lastWhere(
        (entry) => entry['message'] == 'llm.request.start',
      );
      expect(start['data'],
          containsPair('cacheStrategy', LlmCacheStrategy.providerHints.name));
      expect(start['data'], containsPair('cacheRetention', 'in_memory'));
      expect(start['data'], containsPair('cacheKeyPresent', false));
    });

    test('records trace events for streaming planner requests', () async {
      final firstChunk = jsonEncode({
        'id': 'chatcmpl_stream',
        'choices': [
          {
            'delta': {
              'content': '最',
            },
          },
        ],
      });
      final collected = <Map<String, dynamic>>[];
      final client = _RecordingHttpClient(
        handler: (request) => http.StreamedResponse(
          Stream<List<int>>.fromIterable([
            utf8.encode('data: $firstChunk\n\n'),
            utf8.encode('data: [DONE]\n'),
          ]),
          200,
          headers: {'content-type': 'text/event-stream; charset=utf-8'},
        ),
      );
      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1/chat/completions',
        httpClient: client,
        traceEmitter: (tag, message, {level = LogLevel.info, data}) {
          collected.add({
            'tag': tag,
            'message': message,
            'level': level.name,
            if (data != null) 'data': data,
          });
        },
      );

      final decision = await llm.planTurnDecision(
        carriers: [
          SyntheticCarrier.user('直接回答'),
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
        config: ChatConfig(systemPrompt: ''),
        availableTools: const [],
      );

      expect(decision, isNotNull);
      expect(
        collected.where((entry) => entry['message'] == 'llm.request.start'),
        isNotEmpty,
      );
      expect(
        collected.where((entry) => entry['message'] == 'llm.first_chunk'),
        isNotEmpty,
      );
      expect(
        collected.where((entry) => entry['message'] == 'llm.request.done'),
        isNotEmpty,
      );
    });

    for (final endpoint in [
      'api.openai.com',
      'api.minimax.io',
      'api.minimaxi.com',
      'planner.example'
    ]) {
      test('Chat Completions planner requests streaming usage at $endpoint',
          () async {
        final doneTraces = <Map<String, dynamic>?>[];
        final client = _RecordingHttpClient(
          handler: (_) => http.StreamedResponse(
            Stream.value(utf8.encode(
              'data: {"id":"cache","choices":[{"delta":{"content":"done"}}]}\n\n'
              'data: {"id":"cache","choices":[],"usage":{"prompt_tokens":28,"completion_tokens":2,"prompt_tokens_details":{"cached_tokens":16}}}\n\n'
              'data: [DONE]\n\n',
            )),
            200,
            headers: {'content-type': 'text/event-stream'},
          ),
        );
        final llm = await _buildLlm(
          baseUrl: 'https://$endpoint/v1/chat/completions',
          httpClient: client,
          traceEmitter: (tag, message, {level = LogLevel.info, data}) {
            if (message == 'llm.request.done') doneTraces.add(data);
          },
        );
        final decision = await llm.planTurnDecision(
          carriers: const [SyntheticCarrier.user('Continue')],
          activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
          currentTurnRunning: true,
          config: ChatConfig(systemPrompt: ''),
          availableTools: const [],
        );

        expect(decision?.assistantMessage, 'done');
        expect(client.lastRequestBody?['stream'], true);
        expect(client.lastRequestBody?['stream_options'],
            endpoint == 'planner.example' ? null : {'include_usage': true});
        expect(doneTraces.single, containsPair('totalInputTokens', 28));
        expect(doneTraces.single, containsPair('cacheHitInputTokens', 16));
        expect(doneTraces.single, containsPair('cacheUncachedInputTokens', 12));
      });
    }

    for (final endpoint in ['api.anthropic.com', 'planner.example']) {
      test(
          'Anthropic planner preserves the request format and records SSE usage at $endpoint',
          () async {
        final isNative = endpoint == 'api.anthropic.com';
        final frames = [
          {
            'type': 'message_start',
            'message': {
              'id': 'msg_cache_usage',
              'type': 'message',
              'role': 'assistant',
              'model': 'claude-sonnet-4-6',
              'content': [],
              'usage': {
                'input_tokens': 20,
                'cache_read_input_tokens': 1900,
                'cache_creation_input_tokens': 80,
                'output_tokens': 0,
              },
            },
          },
          {
            'type': 'content_block_start',
            'index': 0,
            'content_block': {'type': 'text', 'text': ''},
          },
          {
            'type': 'content_block_delta',
            'index': 0,
            'delta': {'type': 'text_delta', 'text': 'done'},
          },
          {'type': 'content_block_stop', 'index': 0},
          {
            'type': 'message_delta',
            'delta': {'stop_reason': 'end_turn'},
            'usage': {'output_tokens': 2, 'cache_creation_input_tokens': 100},
          },
          {'type': 'message_stop'},
        ];
        final client = _RecordingHttpClient(handler: (request) {
          if (!isNative) {
            final payload = jsonDecode(request.body) as Map<String, dynamic>;
            if (payload['system'] is! String ||
                request.body.contains('"cache_control"')) {
              return http.Response(
                '{"error":{"message":"Only a string system is supported"}}',
                400,
                headers: {'content-type': 'application/json'},
              );
            }
          }
          return http.StreamedResponse(
            Stream.fromIterable(frames.map((frame) => utf8.encode(
                  'event: ${frame['type']}\ndata: ${jsonEncode(frame)}\n\n',
                ))),
            200,
            headers: {'content-type': 'text/event-stream'},
          );
        });
        final doneTraces = <Map<String, dynamic>?>[];
        final llm = await _buildLlm(
          baseUrl: 'https://$endpoint/v1/messages',
          modelId: 'claude-sonnet-4-6',
          httpClient: client,
          traceEmitter: (tag, message, {level = LogLevel.info, data}) {
            if (message == 'llm.request.done') doneTraces.add(data);
          },
        );

        final decision = await llm.planTurnDecision(
          carriers: const [
            SyntheticCarrier.system('Stable prefix'),
            SyntheticCarrier.system('Turn-specific reminder'),
            SyntheticCarrier.user('Continue'),
            SyntheticCarrier.runtimeReminder('Time changes every request'),
          ],
          activeApiStyle: ChatTurnProviderStyle.anthropicMessages,
          currentTurnRunning: true,
          config: ChatConfig(systemPrompt: ''),
          availableTools: const [],
        );

        final payload = client.lastRequestBody!;
        expect(
          payload['system'],
          isNative
              ? [
                  {
                    'type': 'text',
                    'text': 'Stable prefix',
                    'cache_control': {'type': 'ephemeral'},
                  },
                  {'type': 'text', 'text': '\n\nTurn-specific reminder'},
                ]
              : 'Stable prefix\n\nTurn-specific reminder',
        );
        final messages = payload['messages'] as List;
        expect(messages, [
          {
            'role': 'user',
            'content': [
              {
                'type': 'text',
                'text': 'Continue',
                if (isNative) 'cache_control': {'type': 'ephemeral'},
              },
            ],
          },
          {
            'role': 'user',
            'content': [
              {'type': 'text', 'text': 'Time changes every request'},
            ],
          },
        ]);
        expect(payload, isNot(contains('cache_control')));
        expect(decision?.assistantMessage, 'done');
        expect(decision!.providerState, isNot(contains('_usage')));
        expect(
            doneTraces.single,
            containsPair(
                'cacheStrategy', isNative ? 'providerHints' : 'observeOnly'));
        expect(doneTraces.single, containsPair('inputTokens', 20));
        expect(doneTraces.single, containsPair('outputTokens', 2));
        expect(doneTraces.single, containsPair('cacheReadInputTokens', 1900));
        expect(doneTraces.single, containsPair('cacheWriteInputTokens', 100));
        expect(doneTraces.single, containsPair('totalInputTokens', 2020));
        expect(doneTraces.single, containsPair('cacheHitInputTokens', 1900));
        expect(
            doneTraces.single, containsPair('cacheUncachedInputTokens', 120));
      });
    }

    for (final eventType in ['response.completed', 'response.done']) {
      test('records Responses streaming usage from $eventType', () async {
        const usage = {
          'input_tokens': 24,
          'input_tokens_details': {'cached_tokens': 16},
          'output_tokens': 5,
          'total_tokens': 29,
        };
        final delta = jsonEncode({
          'type': 'response.output_text.delta',
          'response_id': 'resp_usage',
          'output_index': 0,
          'content_index': 0,
          'delta': '已完成',
        });
        final completed = jsonEncode({
          'type': eventType,
          'response': {
            'id': 'resp_usage',
            'object': 'response',
            'created_at': 123,
            'status': 'completed',
            'output': [],
            'usage': usage,
          },
        });
        final doneTraces = <Map<String, dynamic>?>[];
        final llm = await _buildLlm(
          baseUrl: 'https://planner.example/v1/responses',
          httpClient: _RecordingHttpClient(
            handler: (request) => http.StreamedResponse(
              Stream<List<int>>.fromIterable([
                utf8.encode('data: $delta\n\n'),
                utf8.encode('data: $completed\n\n'),
                utf8.encode('data: [DONE]\n\n'),
              ]),
              200,
              headers: {'content-type': 'text/event-stream; charset=utf-8'},
            ),
          ),
          traceEmitter: (tag, message, {level = LogLevel.info, data}) {
            if (message == 'llm.request.done') doneTraces.add(data);
          },
        );

        final decision = await llm.planTurnDecision(
          carriers: const [SyntheticCarrier.user('直接回答')],
          activeApiStyle: ChatTurnProviderStyle.openaiResponses,
          currentTurnRunning: false,
          config: ChatConfig(systemPrompt: ''),
          availableTools: const [],
        );

        expect(decision?.assistantMessage, '已完成');
        expect(decision?.isTerminal, isTrue);
        expect(doneTraces.single, containsPair('inputTokens', 24));
        expect(doneTraces.single, containsPair('outputTokens', 5));
        expect(doneTraces.single, containsPair('cachedInputTokens', 16));
        expect(doneTraces.single, containsPair('totalInputTokens', 24));
        expect(doneTraces.single, containsPair('cacheHitInputTokens', 16));
        expect(doneTraces.single, containsPair('cacheUncachedInputTokens', 8));
        expect(doneTraces.single, containsPair('rawUsage', usage));
      });
    }

    test('chat completions keeps readable text from a text-only length stop',
        () async {
      final firstChunk = jsonEncode({
        'id': 'chatcmpl_stream',
        'choices': [
          {
            'delta': {
              'reasoning_content': '先分析',
              'content': '最终',
            },
          },
        ],
      });
      final secondChunk = jsonEncode({
        'id': 'chatcmpl_stream',
        'choices': [
          {
            'finish_reason': 'length',
            'delta': {
              'content': '答案',
            },
          },
        ],
      });
      final client = _RecordingHttpClient(
        handler: (request) => http.StreamedResponse(
          Stream<List<int>>.fromIterable([
            utf8.encode('data: $firstChunk\n\n'),
            utf8.encode('data: $secondChunk\n\n'),
            utf8.encode('data: [DONE]\n'),
          ]),
          200,
          headers: {'content-type': 'text/event-stream; charset=utf-8'},
        ),
      );
      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1/chat/completions',
        httpClient: client,
      );

      final decision = await llm.planTurnDecision(
        carriers: [
          SyntheticCarrier.user('直接回答'),
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
        config: ChatConfig(systemPrompt: ''),
        availableTools: const [],
      );

      expect(client.lastRequestBody?['stream'], isTrue);
      expect(decision, isNotNull);
      expect(decision!.toolCalls, isEmpty);
      expect(decision.assistantMessage, '最终答案');
      expect(decision.visibleReasoning, '先分析');
      expect(decision.isTerminal, isTrue);
    });

    for (final (label, arguments) in [
      ('incomplete JSON', '{"query":"synthetic_argument_marker'),
      ('complete JSON', '{"query":"synthetic_argument_marker"}'),
    ]) {
      test('chat completions rejects a length-stopped tool batch with $label',
          () async {
        final chunks = [
          {
            'id': 'chatcmpl_stream',
            'choices': [
              {
                'delta': {
                  'content': '准备查找记录',
                  'tool_calls': [
                    {
                      'index': 0,
                      'id': 'call_1',
                      'function': {
                        'name': 'search_chat_history',
                        'arguments': arguments,
                      },
                    },
                  ],
                },
              },
            ],
          },
          {
            'id': 'chatcmpl_stream',
            'choices': [
              {'finish_reason': 'length'},
            ],
          },
        ];
        var requests = 0;
        final client = _RecordingHttpClient(handler: (request) {
          requests++;
          return http.StreamedResponse(
            Stream<List<int>>.fromIterable([
              for (final chunk in chunks)
                utf8.encode('data: ${jsonEncode(chunk)}\n\n'),
              utf8.encode('data: [DONE]\n\n'),
            ]),
            200,
            headers: {'content-type': 'text/event-stream'},
          );
        });
        final failures = <Map<String, dynamic>?>[];
        var completions = 0;
        final llm = await _buildLlm(
          baseUrl: 'https://planner.example/v1/chat/completions',
          httpClient: client,
          traceEmitter: (tag, message, {level = LogLevel.info, data}) {
            if (message == 'llm.request.failed') failures.add(data);
            if (message == 'llm.request.done') completions++;
          },
        );

        await expectLater(
          llm.planTurnDecision(
            carriers: const [SyntheticCarrier.user('查历史记录')],
            activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
            currentTurnRunning: false,
            config: ChatConfig(systemPrompt: ''),
            availableTools: const [],
          ),
          throwsA(isA<PlannerOutputTruncatedException>()),
        );
        expect(requests, 1);
        expect(completions, 0);
        expect(
            failures.single,
            containsPair('diagnosticCode',
                PlannerOutputTruncatedException.diagnosticCode));
        expect(jsonEncode(failures.single),
            isNot(contains('synthetic_argument_marker')));
      });
    }

    test('chat completions streaming planner returns null on empty stream',
        () async {
      final client = _RecordingHttpClient(
        handler: (request) => http.StreamedResponse(
          Stream<List<int>>.fromIterable([
            utf8.encode('data: [DONE]\n'),
          ]),
          200,
          headers: {'content-type': 'text/event-stream; charset=utf-8'},
        ),
      );
      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1/chat/completions',
        httpClient: client,
      );

      final decision = await llm.planTurnDecision(
        carriers: [
          SyntheticCarrier.user('继续'),
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
        config: ChatConfig(systemPrompt: ''),
        availableTools: const [],
      );

      expect(client.lastRequestBody?['stream'], isTrue);
      expect(decision, isNull);
    });

    test('responses streaming planner assembles terminal assistant decision',
        () async {
      final firstChunk = jsonEncode({
        'type': 'response.reasoning.delta',
        'response': {'id': 'resp_stream'},
        'delta': '先分析',
      });
      final secondChunk = jsonEncode({
        'type': 'response.output_text.delta',
        'response': {'id': 'resp_stream'},
        'delta': '最终',
      });
      final thirdChunk = jsonEncode({
        'type': 'response.output_text.delta',
        'response': {'id': 'resp_stream'},
        'delta': '答案',
      });
      final client = _RecordingHttpClient(
        handler: (request) => http.StreamedResponse(
          Stream<List<int>>.fromIterable([
            utf8.encode('data: $firstChunk\n\n'),
            utf8.encode('data: $secondChunk\n\n'),
            utf8.encode('data: $thirdChunk\n\n'),
            utf8.encode('data: [DONE]\n'),
          ]),
          200,
          headers: {'content-type': 'text/event-stream; charset=utf-8'},
        ),
      );
      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1',
        httpClient: client,
      );

      final decision = await llm.planTurnDecision(
        carriers: [
          SyntheticCarrier.user('直接回答'),
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiResponses,
        currentTurnRunning: false,
        config: ChatConfig(systemPrompt: ''),
        availableTools: const [],
      );

      expect(client.lastRequestBody?['stream'], isTrue);
      expect(decision, isNotNull);
      expect(decision!.toolCalls, isEmpty);
      expect(decision.assistantMessage, '最终答案');
      expect(decision.visibleReasoning, '先分析');
      expect(
          decision.providerState, containsPair('response_id', 'resp_stream'));
      expect(decision.isTerminal, isTrue);
    });

    test('responses streaming planner returns null on empty stream', () async {
      final client = _RecordingHttpClient(
        handler: (request) => http.StreamedResponse(
          Stream<List<int>>.fromIterable([
            utf8.encode('data: [DONE]\n'),
          ]),
          200,
          headers: {'content-type': 'text/event-stream; charset=utf-8'},
        ),
      );
      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1',
        httpClient: client,
      );

      final decision = await llm.planTurnDecision(
        carriers: [
          SyntheticCarrier.user('继续'),
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiResponses,
        currentTurnRunning: false,
        config: ChatConfig(systemPrompt: ''),
        availableTools: const [],
      );

      expect(client.lastRequestBody?['stream'], isTrue);
      expect(decision, isNull);
    });

    test(
        'responses streaming planner tolerates provider-incompatible completed event',
        () async {
      final textChunk = jsonEncode({
        'type': 'response.output_text.delta',
        'response': {'id': 'resp_stream_partial'},
        'output_index': 0,
        'content_index': 0,
        'delta': '最终答案',
      });
      final completedChunk = jsonEncode({
        'type': 'response.completed',
        'response': {
          'id': 'resp_stream_partial',
          'object': 'response',
          'created_at': 123,
          'status': 'completed',
          'output': null,
        },
      });
      final client = _RecordingHttpClient(
        handler: (request) => http.StreamedResponse(
          Stream<List<int>>.fromIterable([
            utf8.encode('data: $textChunk\n\n'),
            utf8.encode('data: $completedChunk\n\n'),
            utf8.encode('data: [DONE]\n'),
          ]),
          200,
          headers: {'content-type': 'text/event-stream; charset=utf-8'},
        ),
      );
      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1',
        httpClient: client,
      );

      final decision = await llm.planTurnDecision(
        carriers: [
          SyntheticCarrier.user('直接回答'),
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiResponses,
        currentTurnRunning: false,
        config: ChatConfig(systemPrompt: ''),
        availableTools: const [],
      );

      expect(client.lastRequestBody?['stream'], isTrue);
      expect(decision, isNotNull);
      expect(decision!.assistantMessage, '最终答案');
      expect(decision.providerState,
          containsPair('response_id', 'resp_stream_partial'));
      expect(decision.isTerminal, isTrue);
    });

    test('streaming planner does not idle-timeout while chunks keep arriving',
        () async {
      final firstChunk = jsonEncode({
        'id': 'chatcmpl_stream',
        'choices': [
          {
            'delta': {
              'content': '最',
            },
          },
        ],
      });
      final secondChunk = jsonEncode({
        'id': 'chatcmpl_stream',
        'choices': [
          {
            'delta': {
              'content': '终答案',
            },
          },
        ],
      });
      final client = _RecordingHttpClient(
        handler: (request) => http.StreamedResponse(
          (() async* {
            yield utf8.encode('data: $firstChunk\n\n');
            await Future<void>.delayed(const Duration(milliseconds: 10));
            yield utf8.encode('data: $secondChunk\n\n');
            await Future<void>.delayed(const Duration(milliseconds: 10));
            yield utf8.encode('data: [DONE]\n');
          })(),
          200,
          headers: {'content-type': 'text/event-stream; charset=utf-8'},
        ),
      );
      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1/chat/completions',
        httpClient: client,
        plannerStreamIdleTimeout: const Duration(milliseconds: 50),
        plannerStreamOverallTimeout: const Duration(milliseconds: 200),
      );

      final decision = await llm.planTurnDecision(
        carriers: [
          SyntheticCarrier.user('直接回答'),
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
        config: ChatConfig(systemPrompt: ''),
        availableTools: const [],
      );

      expect(decision, isNotNull);
      expect(decision!.assistantMessage, '最终答案');
      expect(decision.isTerminal, isTrue);
    });

    test('streaming planner fails on idle timeout without new chunks',
        () async {
      final firstChunk = jsonEncode({
        'id': 'chatcmpl_stream',
        'choices': [
          {
            'delta': {
              'content': '最',
            },
          },
        ],
      });
      final client = _RecordingHttpClient(
        handler: (request) => http.StreamedResponse(
          (() async* {
            yield utf8.encode('data: $firstChunk\n\n');
            await Future<void>.delayed(const Duration(milliseconds: 80));
            yield utf8.encode('data: [DONE]\n');
          })(),
          200,
          headers: {'content-type': 'text/event-stream; charset=utf-8'},
        ),
      );
      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1/chat/completions',
        httpClient: client,
        plannerStreamIdleTimeout: const Duration(milliseconds: 20),
        plannerStreamOverallTimeout: const Duration(milliseconds: 200),
        mainFlowNetworkRetryAttempts: 1,
      );

      await expectLater(
        () => llm.planTurnDecision(
          carriers: [
            SyntheticCarrier.user('直接回答'),
          ],
          activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
          currentTurnRunning: false,
          config: ChatConfig(systemPrompt: ''),
          availableTools: const [],
        ),
        throwsA(isA<TimeoutException>()),
      );
    });

    test('streaming planner fails on overall timeout despite incoming chunks',
        () async {
      final client = _RecordingHttpClient(
        handler: (request) => http.StreamedResponse(
          (() async* {
            for (var index = 0; index < 10; index += 1) {
              final chunk = jsonEncode({
                'id': 'chatcmpl_stream',
                'choices': [
                  {
                    'delta': {
                      'content': 'a',
                    },
                  },
                ],
              });
              yield utf8.encode('data: $chunk\n\n');
              await Future<void>.delayed(const Duration(milliseconds: 10));
            }
          })(),
          200,
          headers: {'content-type': 'text/event-stream; charset=utf-8'},
        ),
      );
      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1/chat/completions',
        httpClient: client,
        plannerStreamIdleTimeout: const Duration(milliseconds: 50),
        plannerStreamOverallTimeout: const Duration(milliseconds: 30),
        mainFlowNetworkRetryAttempts: 1,
      );

      await expectLater(
        () => llm.planTurnDecision(
          carriers: [
            SyntheticCarrier.user('直接回答'),
          ],
          activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
          currentTurnRunning: false,
          config: ChatConfig(systemPrompt: ''),
          availableTools: const [],
        ),
        throwsA(isA<TimeoutException>()),
      );
    });

    test('reports planner retry progress on timeout', () async {
      var attempts = 0;
      final progressEvents = <LlmRetryProgress>[];
      final client = _RecordingHttpClient(
        handler: (request) {
          attempts += 1;
          if (attempts < 3) {
            throw TimeoutException('planner timeout');
          }
          return http.Response(
            jsonEncode({
              'choices': [
                {
                  'message': {
                    'role': 'assistant',
                    'content': '重试后成功。',
                  },
                },
              ],
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        },
      );
      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1/chat/completions',
        httpClient: client,
        mainFlowNetworkRetryAttempts: 3,
        retryDelayBuilder: (_) => Duration.zero,
      );

      final decision = await llm.planTurnDecision(
        carriers: [
          SyntheticCarrier.user('继续'),
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
        config: ChatConfig(systemPrompt: ''),
        availableTools: const [],
        onRetryScheduled: progressEvents.add,
      );

      expect(attempts, 3);
      expect(decision, isNotNull);
      expect(decision!.assistantMessage, '重试后成功。');
      expect(progressEvents, hasLength(2));
      expect(progressEvents.first.attempt, 1);
      expect(progressEvents.first.maxAttempts, 3);
      expect(progressEvents.last.attempt, 2);
    });

    test('does not emit planner retry progress after final timeout', () async {
      var attempts = 0;
      final progressEvents = <LlmRetryProgress>[];
      final client = _RecordingHttpClient(
        handler: (request) {
          attempts += 1;
          throw TimeoutException('planner timeout');
        },
      );
      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1/chat/completions',
        httpClient: client,
        plannerRequestTimeout: const Duration(milliseconds: 10),
        mainFlowNetworkRetryAttempts: 3,
        retryDelayBuilder: (_) => Duration.zero,
      );

      await expectLater(
        () => llm.planTurnDecision(
          carriers: [
            SyntheticCarrier.user('继续'),
          ],
          activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
          currentTurnRunning: false,
          config: ChatConfig(systemPrompt: ''),
          availableTools: const [],
          onRetryScheduled: progressEvents.add,
        ),
        throwsA(isA<TimeoutException>()),
      );
      expect(attempts, 3);
      expect(progressEvents, hasLength(2));
    });

    test('chat completions decision keeps assistant text when tool calls exist',
        () async {
      final client = _RecordingHttpClient(
        handler: (request) => http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {
                  'role': 'assistant',
                  'content': '我先读取这个页面。',
                  'tool_calls': [
                    {
                      'id': 'call_1',
                      'type': 'function',
                      'function': {
                        'name': 'fetch_webpage',
                        'arguments': jsonEncode({
                          'url': 'https://example.com/article',
                        }),
                      },
                    },
                  ],
                },
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        ),
      );

      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1/chat/completions',
        httpClient: client,
      );

      final decision = await llm.planTurnDecision(
        carriers: const [
          SyntheticCarrier.user('请读取 https://example.com/article'),
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
        config: ChatConfig(systemPrompt: ''),
        availableTools: const [
          PlannerToolOption(
            name: 'fetch_webpage',
            description: '当用户已经提供 URL 时读取网页内容。',
            inputSchema: {
              'type': 'object',
              'properties': {
                'url': {'type': 'string'},
              },
              'required': ['url'],
            },
          ),
        ],
      );

      expect(decision, isNotNull);
      expect(decision!.assistantMessage, '我先读取这个页面。');
      expect(decision.toolCalls.single.toolName, 'fetch_webpage');
      expect(decision.isTerminal, isFalse);
    });

    test(
        'responses decision keeps assistant text when output mixes message and function_call',
        () async {
      final client = _RecordingHttpClient(
        handler: (request) => http.Response(
          jsonEncode({
            'id': 'resp_mixed',
            'output': [
              {
                'type': 'message',
                'content': [
                  {
                    'type': 'output_text',
                    'text': '我先搜索一下。',
                  },
                ],
              },
              {
                'type': 'function_call',
                'call_id': 'fc_1',
                'name': 'web_search',
                'arguments': jsonEncode({
                  'query': 'OpenAI 最新发布',
                }),
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        ),
      );

      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1',
        httpClient: client,
      );

      final decision = await llm.planTurnDecision(
        carriers: [
          SyntheticCarrier.user('帮我查 OpenAI 最新发布'),
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiResponses,
        currentTurnRunning: false,
        config: ChatConfig(systemPrompt: ''),
        availableTools: const [
          PlannerToolOption(
            name: 'web_search',
            description: '当用户需要外部资料或最新信息时联网搜索。',
            inputSchema: {
              'type': 'object',
              'properties': {
                'query': {'type': 'string'},
              },
              'required': ['query'],
            },
          ),
        ],
      );

      expect(decision, isNotNull);
      expect(decision!.assistantMessage, '我先搜索一下。');
      expect(decision.toolCalls.single.toolName, 'web_search');
      expect(decision.providerState, containsPair('response_id', 'resp_mixed'));
      expect(decision.isTerminal, isFalse);
    });

    test('chat completions decision includes runtime provider metadata',
        () async {
      final client = _RecordingHttpClient(
        handler: (request) => http.Response(
          jsonEncode({
            'id': 'chatcmpl_123',
            'choices': [
              {
                'message': {
                  'role': 'assistant',
                  'tool_calls': [
                    {
                      'id': 'call_1',
                      'type': 'function',
                      'function': {
                        'name': 'search_chat_history',
                        'arguments': jsonEncode({'query': '数据库版本'}),
                      },
                    },
                  ],
                },
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        ),
      );

      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1/chat/completions',
        httpClient: client,
      );

      final decision = await llm.planTurnDecision(
        carriers: [
          SyntheticCarrier.user('查数据库版本'),
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
        config: ChatConfig(systemPrompt: ''),
        availableTools: const [
          PlannerToolOption(
            name: 'search_chat_history',
            description: '搜索聊天历史',
            inputSchema: {
              'type': 'object',
              'properties': {
                'query': {'type': 'string'},
              },
              'required': ['query'],
            },
          ),
        ],
      );

      expect(decision, isNotNull);
      expect(
        decision!.providerStyle,
        ChatTurnProviderStyle.openaiChatCompletions,
      );
      expect(decision.modelName, 'gpt-5.4');
      expect(
          decision.providerState, containsPair('response_id', 'chatcmpl_123'));
      expect(decision.toolCalls.single.providerCallId, 'call_1');
    });

    test('responses decision includes runtime provider metadata', () async {
      final client = _RecordingHttpClient(
        handler: (request) => http.Response(
          jsonEncode({
            'id': 'resp_123',
            'output': [
              {
                'type': 'function_call',
                'call_id': 'fc_1',
                'name': 'create_reminder',
                'arguments': jsonEncode({'title': '同步数据库版本确认'}),
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        ),
      );

      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1',
        httpClient: client,
      );

      final decision = await llm.planTurnDecision(
        carriers: [
          SyntheticCarrier.user('今晚 8 点提醒我'),
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiResponses,
        currentTurnRunning: false,
        config: ChatConfig(systemPrompt: ''),
        availableTools: const [
          PlannerToolOption(
            name: 'create_reminder',
            description: '创建提醒',
            inputSchema: {
              'type': 'object',
              'properties': {
                'title': {'type': 'string'},
              },
              'required': ['title'],
            },
          ),
        ],
      );

      expect(decision, isNotNull);
      expect(decision!.providerStyle, ChatTurnProviderStyle.openaiResponses);
      expect(decision.modelName, 'gpt-5.4');
      expect(decision.providerState, containsPair('response_id', 'resp_123'));
      expect(decision.toolCalls.single.providerCallId, 'fc_1');
    });

    test(
        'responses decision preserves response_id even when payload store is false',
        () async {
      final client = _RecordingHttpClient(
        handler: (request) => http.Response(
          jsonEncode({
            'id': 'resp_unstored',
            'store': false,
            'output': [
              {
                'type': 'function_call',
                'call_id': 'fc_1',
                'name': 'search_chat_history',
                'arguments': jsonEncode({'query': '数据库版本'}),
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        ),
      );

      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1',
        httpClient: client,
      );

      final decision = await llm.planTurnDecision(
        carriers: [
          SyntheticCarrier.user('查数据库版本'),
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiResponses,
        currentTurnRunning: false,
        config: ChatConfig(systemPrompt: ''),
        availableTools: const [
          PlannerToolOption(
            name: 'search_chat_history',
            description: '搜索聊天历史',
            inputSchema: {
              'type': 'object',
              'properties': {
                'query': {'type': 'string'},
              },
              'required': ['query'],
            },
          ),
        ],
      );

      expect(decision, isNotNull);
      expect(decision!.providerStyle, ChatTurnProviderStyle.openaiResponses);
      expect(
          decision.providerState, containsPair('response_id', 'resp_unstored'));
      expect(decision.toolCalls.single.providerCallId, 'fc_1');
    });

    test(
        'chat completions decision preserves duplicate multi-tool calls as parsed',
        () async {
      final client = _RecordingHttpClient(
        handler: (request) => http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {
                  'role': 'assistant',
                  'tool_calls': [
                    {
                      'id': 'call_1',
                      'type': 'function',
                      'function': {
                        'name': 'search_chat_history',
                        'arguments': jsonEncode({
                          'query': '数据库版本',
                          'maxResults': 5,
                        }),
                      },
                    },
                    {
                      'id': 'call_2',
                      'type': 'function',
                      'function': {
                        'name': 'search_chat_history',
                        'arguments': jsonEncode({
                          'query': '数据库版本',
                          'maxResults': 5,
                        }),
                      },
                    },
                  ],
                },
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        ),
      );

      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1/chat/completions',
        httpClient: client,
      );

      final decision = await llm.planTurnDecision(
        carriers: [
          SyntheticCarrier.user('查数据库版本并继续下一步'),
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
        config: ChatConfig(systemPrompt: ''),
        availableTools: const [
          PlannerToolOption(
            name: 'search_chat_history',
            description: '搜索聊天历史',
            inputSchema: {
              'type': 'object',
              'properties': {
                'query': {'type': 'string'},
                'maxResults': {'type': 'number'},
              },
              'required': ['query'],
            },
          ),
        ],
      );

      expect(decision, isNotNull);
      expect(decision!.toolCalls, hasLength(2));
      expect(
        decision.toolCalls[0].toolName,
        'search_chat_history',
      );
      expect(
        decision.toolCalls[1].toolName,
        'search_chat_history',
      );
      expect(
        decision.toolCalls[0].arguments,
        decision.toolCalls[1].arguments,
      );
    });

    test('chat completions decision relies on transcript replay only',
        () async {
      final client = _RecordingHttpClient(
        handler: (request) => http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {
                  'role': 'assistant',
                  'content': '直接回答',
                },
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        ),
      );

      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1/chat/completions',
        httpClient: client,
      );

      await llm.planTurnDecision(
        carriers: [
          SyntheticCarrier.user('继续'),
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
        config: ChatConfig(systemPrompt: ''),
        availableTools: const [],
      );

      expect(client.lastRequestBody, isNotNull);
      expect(
          client.lastRequestBody!.containsKey('previous_response_id'), isFalse);
    });

    test('responses decision keeps provider storage disabled for planner calls',
        () async {
      final client = _RecordingHttpClient(
        handler: (request) => http.Response(
          jsonEncode({
            'id': 'resp_store',
            'output': [
              {
                'type': 'function_call',
                'call_id': 'fc_store',
                'name': 'ask_user_question',
                'arguments': jsonEncode({
                  'questions': [
                    {
                      'id': 'q1',
                      'header': '方案',
                      'question': '请选择方案',
                      'options': [
                        {'label': 'A', 'description': '方案 A'},
                      ],
                    },
                  ],
                }),
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        ),
      );

      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1',
        httpClient: client,
      );

      await llm.planTurnDecision(
        carriers: [
          SyntheticCarrier.user('请先问我需要哪个方案'),
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiResponses,
        currentTurnRunning: false,
        config: ChatConfig(systemPrompt: ''),
        availableTools: const [
          PlannerToolOption(
            name: 'ask_user_question',
            description: '当必须向用户补充关键信息时发起结构化提问。',
            inputSchema: {
              'type': 'object',
              'properties': {
                'questions': {'type': 'array'},
              },
              'required': ['questions'],
            },
          ),
        ],
      );

      expect(client.lastRequestBody?['store'], isFalse);
    });

    test('anthropic decision includes runtime provider metadata', () async {
      final client = _RecordingHttpClient(
        handler: (request) => http.Response(
          jsonEncode({
            'id': 'msg_123',
            'content': [
              {
                'type': 'tool_use',
                'id': 'toolu_123',
                'name': 'web_search',
                'input': {
                  'query': 'Anthropic API',
                },
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        ),
      );

      final llm = await _buildLlm(
        baseUrl: 'https://anthropic.example/v1/messages',
        httpClient: client,
      );

      final decision = await llm.planTurnDecision(
        carriers: [
          SyntheticCarrier.user('继续搜索'),
        ],
        activeApiStyle: ChatTurnProviderStyle.anthropicMessages,
        currentTurnRunning: false,
        config: ChatConfig(systemPrompt: ''),
        availableTools: const [
          PlannerToolOption(
            name: 'web_search',
            description: '搜索外部资料',
            inputSchema: {
              'type': 'object',
              'properties': {
                'query': {'type': 'string'},
              },
              'required': ['query'],
            },
          ),
        ],
      );

      expect(decision, isNotNull);
      expect(decision!.providerStyle, ChatTurnProviderStyle.anthropicMessages);
      expect(decision.modelName, 'gpt-5.4');
      expect(decision.providerState, containsPair('message_id', 'msg_123'));
      expect(decision.toolCalls.single.providerCallId, 'toolu_123');
    });

    test('anthropic planner streaming uses runtime registry dispatch',
        () async {
      final runtime = _CountingRuntime(
        streamResult: ProtocolStreamExecutionResult(
          events: const Stream.empty(),
          nonStreamingFallbackJson: {
            'id': 'msg_123',
            'content': [
              {
                'type': 'tool_use',
                'id': 'toolu_123',
                'name': 'web_search',
                'input': {'query': 'Anthropic API'},
              },
            ],
          },
        ),
      );
      final llm = await _buildLlm(
        baseUrl: 'https://anthropic.example/v1/messages',
        runtimeRegistry: ProtocolRuntimeRegistry(
          runtimes: {
            ApiStyle.chatCompletions: _CountingRuntime(),
            ApiStyle.responses: _CountingRuntime(),
            ApiStyle.anthropicMessages: runtime,
          },
        ),
      );

      final decision = await llm.planTurnDecision(
        carriers: [
          SyntheticCarrier.user('继续搜索'),
        ],
        activeApiStyle: ChatTurnProviderStyle.anthropicMessages,
        currentTurnRunning: false,
        config: ChatConfig(systemPrompt: ''),
        availableTools: const [
          PlannerToolOption(
            name: 'web_search',
            description: '搜索外部资料',
            inputSchema: {
              'type': 'object',
              'properties': {
                'query': {'type': 'string'},
              },
              'required': ['query'],
            },
          ),
        ],
      );

      expect(runtime.streamExecuteCalls, 1);
      expect(decision, isNotNull);
      expect(decision!.toolCalls, hasLength(1));
      expect(decision.toolCalls.single.toolName, 'web_search');
    });
  });

  group('image input payloads', () {
    test(
        'chat completions keeps every photo in planner and direct sends in order',
        () {
      final photos = [
        for (final name in ['b', 'a'])
          ChatAttachment.image(
              localId: name,
              fileName: '$name.png',
              mimeType: 'image/png',
              status: ChatAttachmentStatus.ready,
              localPath: 'https://example.com/$name.png'),
      ];
      const adapter = SdkChatCompletionsAdapter();
      final config = ChatConfig(systemPrompt: '');
      final planner = adapter.buildPlannerPayloadFromCarriers(
          carriers: [SyntheticCarrier.user('', attachments: photos)],
          config: config,
          modelName: 'vision',
          availableTools: const [],
          parallelToolCalls: false);
      final direct = adapter.buildChatPayload(messages: [
        ChatMessage(text: '', role: MessageRole.user, attachments: photos)
      ], config: config, modelName: 'vision', stream: false);
      for (final payload in [planner, direct]) {
        final parts = (payload['messages'] as List).last['content'] as List;
        expect(parts.map((part) => part['image_url']['url']),
            photos.map((p) => p.localPath));
      }
    });

    test('responses adapter serializes image attachments as input_image items',
        () {
      final payload = const SdkResponsesAdapter().buildChatPayload(
        messages: [
          ChatMessage(
            text: 'describe this image',
            role: MessageRole.user,
            attachments: [
              ChatAttachment.image(
                localId: 'att-1',
                fileName: 'demo.png',
                mimeType: 'image/png',
                localPath: 'https://example.com/demo.png',
                status: ChatAttachmentStatus.ready,
              ),
            ],
          ),
        ],
        config: ChatConfig(systemPrompt: ''),
        modelName: 'gpt-4.1',
        stream: false,
      );

      expect(jsonEncode(payload), contains('input_image'));
    });

    test(
        'responses adapter can serialize local file image attachments without persisted data urls',
        () {
      final imageUri = Uri.file('/managed/demo.png', windows: false).toString();
      final payload = const SdkResponsesAdapter().buildChatPayload(
        messages: [
          ChatMessage(
            text: 'describe this image',
            role: MessageRole.user,
            attachments: [
              ChatAttachment.image(
                localId: 'att-1',
                fileName: 'demo.png',
                mimeType: 'image/png',
                localPath: imageUri,
                status: ChatAttachmentStatus.ready,
              ),
            ],
          ),
        ],
        config: ChatConfig(systemPrompt: ''),
        modelName: 'gpt-4.1',
        stream: false,
      );

      expect(jsonEncode(payload), contains('input_image'));
      expect(jsonEncode(payload), contains(imageUri));
    });

    test(
        'chat completions adapter serializes image attachments for multimodal messages',
        () {
      final payload = const SdkChatCompletionsAdapter().buildChatPayload(
        messages: [
          ChatMessage(
            text: 'describe this image',
            role: MessageRole.user,
            attachments: [
              ChatAttachment.image(
                localId: 'att-1',
                fileName: 'demo.png',
                mimeType: 'image/png',
                localPath: 'https://example.com/demo.png',
                status: ChatAttachmentStatus.ready,
              ),
            ],
          ),
        ],
        config: ChatConfig(systemPrompt: ''),
        modelName: 'gpt-4.1-mini',
        stream: false,
      );

      expect(jsonEncode(payload), contains('image_url'));
    });

    test('anthropic adapter serializes image attachments as content blocks',
        () {
      final payload = const SdkAnthropicMessagesAdapter().buildChatPayload(
        messages: [
          ChatMessage(
            text: 'describe this image',
            role: MessageRole.user,
            attachments: [
              ChatAttachment.image(
                localId: 'att-1',
                fileName: 'demo.png',
                mimeType: 'image/png',
                localPath: 'https://example.com/demo.png',
                status: ChatAttachmentStatus.ready,
              ),
            ],
          ),
        ],
        config: ChatConfig(systemPrompt: ''),
        modelName: 'claude-sonnet',
        stream: false,
        requestOptions: const LlmRequestOptions(maxOutputTokens: 12000),
      );

      expect(jsonEncode(payload), contains('"type":"image"'));
    });

    test('anthropic adapter serializes data url images as base64 sources', () {
      final payload = const SdkAnthropicMessagesAdapter().buildChatPayload(
        messages: [
          ChatMessage(
            text: 'describe this image',
            role: MessageRole.user,
            attachments: [
              ChatAttachment.image(
                localId: 'att-1',
                fileName: 'demo.png',
                mimeType: 'image/png',
                localPath: '/managed/demo.png',
                status: ChatAttachmentStatus.ready,
                providerFileRefJson: const {
                  'data_url': 'data:image/png;base64,AAAA',
                },
              ),
            ],
          ),
        ],
        config: ChatConfig(systemPrompt: ''),
        modelName: 'claude-sonnet',
        stream: false,
        requestOptions: const LlmRequestOptions(maxOutputTokens: 12000),
      );

      expect(jsonEncode(payload), contains('"type":"base64"'));
      expect(jsonEncode(payload), contains('"media_type":"image/png"'));
      expect(jsonEncode(payload), contains('"data":"AAAA"'));
    });

    test(
        'anthropic planner payload from carriers serializes image attachments as content blocks',
        () {
      final payload =
          const SdkAnthropicMessagesAdapter().buildPlannerPayloadFromCarriers(
        carriers: [
          SyntheticCarrier.user(
            'describe this image',
            attachments: [
              ChatAttachment.image(
                localId: 'att-1',
                fileName: 'demo.png',
                mimeType: 'image/png',
                localPath: '/managed/demo.png',
                status: ChatAttachmentStatus.ready,
                providerFileRefJson: const {
                  'data_url': 'data:image/png;base64,AAAA',
                },
              ),
            ],
          ),
        ],
        config: ChatConfig(systemPrompt: ''),
        modelName: 'claude-sonnet',
        availableTools: const [],
        parallelToolCalls: false,
      );

      expect(jsonEncode(payload), contains('"type":"image"'));
      expect(jsonEncode(payload), contains('"type":"base64"'));
      expect(jsonEncode(payload), contains('"data":"AAAA"'));
    });
  });

  group('responses continuation builder', () {
    test(
        'sdk responses adapter request spec tolerates raw assistant reasoning items',
        () {
      const adapter = SdkResponsesAdapter();

      expect(
        () => adapter.buildPlannerRequestSpecFromCarriers(
          carriers: const [
            SyntheticCarrier.system('agent'),
            SyntheticCarrier.user('继续'),
            RawAssistantCarrier(
              apiStyle: ChatTurnProviderStyle.openaiResponses,
              rawJson: {
                'output': [
                  {
                    'type': 'reasoning',
                    'id': 'rs_1',
                    'summary': [
                      {'type': 'summary_text', 'text': '先思考一下'},
                    ],
                  },
                  {
                    'type': 'message',
                    'role': 'assistant',
                    'content': [
                      {'type': 'output_text', 'text': 'Let me search'},
                    ],
                  },
                  {
                    'type': 'function_call',
                    'call_id': 'call_1',
                    'name': 'search',
                    'arguments': '{"q":"x"}',
                  },
                ],
              },
            ),
            SyntheticCarrier.toolResult(toolCallId: 'call_1', content: 'OK'),
          ],
          config: ChatConfig(systemPrompt: ''),
          modelName: 'gpt-5',
          availableTools: const [],
          parallelToolCalls: false,
          runtimeConfig: const LLMConfig(
            apiKey: 'key',
            apiUrl: 'https://api.example.com/v1/responses',
            model: 'gpt-5',
          ),
        ),
        returnsNormally,
      );
    });
  });

  group('ConfigurableHttpLLM.summarizeConversation', () {
    test('uses runtime config override for summary request', () async {
      final client = _RecordingHttpClient(
        handler: (request) => http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {
                  'role': 'assistant',
                  'content': 'override summary',
                },
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        ),
      );

      final llm = await _buildLlm(
        baseUrl: 'https://global.example/v1/chat/completions',
        modelId: 'global-model',
        httpClient: client,
      );

      final summary = await llm.summarizeConversationWithConfig(
        [
          ChatMessage(text: '历史消息', role: MessageRole.user),
        ],
        config: ChatConfig(
          systemPrompt: '',
          runtimeConfigOverride: const LLMConfig(
            apiKey: 'override-key',
            apiUrl: 'https://override.example/v1/chat/completions',
            model: 'override-model',
            apiStyle: ApiStyle.chatCompletions,
          ),
        ),
      );

      expect(summary, 'override summary');
      expect(client.lastRequest?.url.host, 'override.example');
      expect(client.lastRequestBody?['model'], 'override-model');
    });

    test('replaces session summary instruction prompt instead of stacking it',
        () async {
      final client = _RecordingHttpClient(
        handler: (request) => http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {
                  'role': 'assistant',
                  'content': 'stable summary',
                },
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        ),
      );

      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1/chat/completions',
        httpClient: client,
      );

      final summary = await llm.summarizeConversation([
        ChatMessage(
          text: SessionSummaryService.summaryInstructionPrompt,
          role: MessageRole.system,
        ),
        ChatMessage(text: '历史消息', role: MessageRole.user),
      ]);

      expect(summary, 'stable summary');
      final messages = client.lastRequestBody?['messages'] as List<dynamic>?;
      expect(messages, isNotNull);
      expect(messages, hasLength(2));
      expect(messages!.first['role'], 'system');
      expect((messages.first['content'] as String),
          contains('Summarize and compress the conversation.'));
      expect((messages.first['content'] as String),
          isNot(contains('请将以下会话历史整理为稳定摘要')));
    });

    test('returns empty string when provider summary is empty', () async {
      final client = _RecordingHttpClient(
        handler: (request) => http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {
                  'role': 'assistant',
                  'content': '   ',
                },
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        ),
      );

      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1/chat/completions',
        httpClient: client,
      );

      final summary = await llm.summarizeConversation([
        ChatMessage(text: '历史消息', role: MessageRole.user),
      ]);

      expect(summary, isEmpty);
    });

    test('injects summary system prompt when input has no system message',
        () async {
      final client = _RecordingHttpClient(
        handler: (request) => http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {
                  'role': 'assistant',
                  'content': 'stable summary',
                },
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        ),
      );

      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1/chat/completions',
        httpClient: client,
      );

      await llm.summarizeConversation([
        ChatMessage(text: '历史消息', role: MessageRole.user),
      ]);

      final messages = client.lastRequestBody?['messages'] as List<dynamic>?;
      expect(messages, isNotNull);
      expect(messages, hasLength(2));
      expect(messages!.first['role'], 'system');
      expect(
        messages.first['content'],
        contains('Summarize and compress the conversation.'),
      );
    });

    test(
        'chat completions summary request posts to configured endpoint without duplicating path',
        () async {
      final client = _RecordingHttpClient(
        handler: (request) => http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {
                  'role': 'assistant',
                  'content': 'stable summary',
                },
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        ),
      );

      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1/chat/completions',
        httpClient: client,
      );

      final summary = await llm.summarizeConversation([
        ChatMessage(text: '历史消息', role: MessageRole.user),
      ]);

      expect(summary, 'stable summary');
      expect(client.lastRequest?.url.path, '/v1/chat/completions');
    });

    test(
        'responses summary request posts to configured endpoint without duplicating path',
        () async {
      final client = _RecordingHttpClient(
        handler: (request) => http.Response(
          jsonEncode({
            'id': 'resp_summary',
            'output': [
              {
                'type': 'message',
                'content': [
                  {
                    'type': 'output_text',
                    'text': 'stable summary',
                  },
                ],
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        ),
      );

      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1/responses',
        httpClient: client,
      );

      final summary = await llm.summarizeConversation([
        ChatMessage(text: '历史消息', role: MessageRole.user),
      ]);

      expect(summary, 'stable summary');
      expect(client.lastRequest?.url.path, '/v1/responses');
    });

    test('retries summary request on socket exception before succeeding',
        () async {
      var attempts = 0;
      final client = _RecordingHttpClient(
        handler: (request) {
          attempts += 1;
          if (attempts < 3) {
            throw http.ClientException('SocketException: broken pipe');
          }
          return http.Response(
            jsonEncode({
              'choices': [
                {
                  'message': {
                    'role': 'assistant',
                    'content': 'stable summary',
                  },
                },
              ],
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        },
      );

      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1/chat/completions',
        httpClient: client,
        mainFlowNetworkRetryAttempts: 3,
      );

      final summary = await llm.summarizeConversation([
        ChatMessage(text: '历史消息', role: MessageRole.user),
      ]);

      expect(attempts, 3);
      expect(summary, 'stable summary');
    });

    test(
        'responses summary request uses side-model native payload without tools',
        () async {
      final client = _RecordingHttpClient(
        handler: (request) => http.Response(
          jsonEncode({
            'id': 'resp_summary',
            'output': [
              {
                'type': 'message',
                'content': [
                  {
                    'type': 'output_text',
                    'text': 'stable summary',
                  },
                ],
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        ),
      );

      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1',
        httpClient: client,
      );

      final summary = await llm.summarizeConversation([
        ChatMessage(text: '历史消息', role: MessageRole.user),
      ]);

      expect(summary, 'stable summary');
      expect(client.lastRequest?.url.path, '/v1/responses');
      expect(client.lastRequestBody?['store'], isFalse);
      expect(client.lastRequestBody?['tools'], isNull);
      expect(client.lastRequestBody?['previous_response_id'], isNull);
    });
  });

  group('ConfigurableHttpLLM.processWebpageContent', () {
    test('fails fast when runtime base URL is invalid', () async {
      final client = _RecordingHttpClient(
        handler: (request) => http.Response('{}', 200),
      );
      final llm = await _buildLlm(
        baseUrl: 'not-a-url',
        httpClient: client,
      );

      expect(
        () => llm.processWebpageContent(
          webpageContent: '网页正文',
          prompt: '提取核心结论',
        ),
        throwsA(isA<Exception>()),
      );
      expect(client.lastRequest, isNull);
    });

    test(
        'responses webpage side-model request uses native payload without tools',
        () async {
      final client = _RecordingHttpClient(
        handler: (request) => http.Response(
          jsonEncode({
            'id': 'resp_webpage',
            'output': [
              {
                'type': 'message',
                'content': [
                  {
                    'type': 'output_text',
                    'text': '处理后的网页结果',
                  },
                ],
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        ),
      );

      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1',
        httpClient: client,
      );

      final result = await llm.processWebpageContent(
        webpageContent: '网页正文',
        prompt: '提取核心结论',
      );

      expect(result, '处理后的网页结果');
      expect(client.lastRequest?.url.path, '/v1/responses');
      expect(client.lastRequestBody?['store'], isFalse);
      expect(client.lastRequestBody?['tools'], isNull);
      expect(client.lastRequestBody?['previous_response_id'], isNull);
    });

    test('ignores unexpected tool calls in webpage side-model response',
        () async {
      final client = _RecordingHttpClient(
        handler: (request) => http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {
                  'role': 'assistant',
                  'content': '网页核心结论',
                  'tool_calls': [
                    {
                      'id': 'call_1',
                      'type': 'function',
                      'function': {
                        'name': 'web_search',
                        'arguments': jsonEncode({'query': 'unexpected'}),
                      },
                    },
                  ],
                },
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        ),
      );

      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1/chat/completions',
        httpClient: client,
      );

      final result = await llm.processWebpageContent(
        webpageContent: '网页正文',
        prompt: '提取核心结论',
      );

      expect(result, '网页核心结论');
    });
  });

  group('request budget', () {
    const small = ModelBudgetProfile(
      modelId: 'small',
      maxContextTokens: 64000,
      reservedOutputTokens: 3600,
      reasoningReserveTokens: 2048,
      safetyMarginTokens: 1024,
    );
    final large = small.copyWith(modelId: 'large', reservedOutputTokens: 8900);
    final registry = ModelBudgetRegistry(
      profiles: const {},
      familyProfiles: {'small': small, 'large': large},
    );

    test('planner output follows family policy before provider caps', () async {
      for (final (model, policy) in [
        ('small-chat', small),
        ('large-chat', large),
      ]) {
        final llm = await _buildLlm(
          baseUrl: 'https://gateway.example/v1/chat/completions',
          modelId: model,
          modelBudgetRegistry: registry,
          capabilityOverride: const ModelCapabilityOverride(
            contextWindowTotal: 64000,
          ),
        );
        final options = await llm.debugRequestOptionsForTest(
          purpose: LlmRequestPurpose.planner,
        );
        expect(options.maxOutputTokens, policy.reservedOutputTokens,
            reason: model);
      }
    });

    test('caps planner maxOutputTokens by resolved capability maxOutputTokens',
        () async {
      final requested = small.reservedOutputTokens;
      for (final (cap, expected) in [
        (requested - 1, requested - 1),
        (requested, requested),
        (requested + 1, requested),
      ]) {
        final llm = await _buildLlm(
          baseUrl: 'https://gateway.example/v1/responses',
          modelId: 'small-chat',
          modelBudgetRegistry: registry,
          capabilityOverride: ModelCapabilityOverride(maxOutputTokens: cap),
        );
        final options = await llm.debugRequestOptionsForTest(
          purpose: LlmRequestPurpose.planner,
        );
        expect(options.maxOutputTokens, expected, reason: 'cap=$cap');
      }
    });

    test('getModelName prefers runtime config override', () async {
      final llm = await _buildLlm(
        baseUrl: 'https://api.openai.com/v1/responses',
        modelId: 'global-model',
      );

      final modelName = llm.getModelName(
        ChatConfig(
          systemPrompt: '',
          runtimeConfigOverride: const LLMConfig(
            apiKey: 'override-key',
            apiUrl: 'https://api.openai.com/v1/responses',
            model: 'override-model',
          ),
        ),
      );

      expect(modelName, 'override-model');
    });
  });
}

class _LoopbackHttpOverrides extends HttpOverrides {}

Map<String, dynamic> _loopbackResponse(ApiStyle style) => switch (style) {
      ApiStyle.chatCompletions => {
          'id': 'chat_fixture',
          'object': 'chat.completion',
          'created': 1,
          'model': 'fixture-model',
          'choices': [
            {
              'index': 0,
              'message': {'role': 'assistant', 'content': 'pong'},
              'finish_reason': 'stop',
            },
          ],
        },
      ApiStyle.responses => {
          'id': 'resp_fixture',
          'object': 'response',
          'status': 'completed',
          'output': [
            {
              'id': 'msg_fixture',
              'type': 'message',
              'role': 'assistant',
              'status': 'completed',
              'content': [
                {'type': 'output_text', 'text': 'pong', 'annotations': []},
              ],
            },
          ],
        },
      ApiStyle.anthropicMessages => {
          'id': 'msg_fixture',
          'type': 'message',
          'role': 'assistant',
          'model': 'fixture-model',
          'content': [
            {'type': 'text', 'text': 'pong'},
          ],
          'stop_reason': 'end_turn',
          'usage': {'input_tokens': 1, 'output_tokens': 1},
        },
    };

Future<ConfigurableHttpLLM> _buildLlm({
  required String baseUrl,
  http.Client? httpClient,
  ProtocolRuntimeRegistry? runtimeRegistry,
  Map<ApiStyle, ApiStyleAdapter>? adapters,
  Duration? plannerRequestTimeout,
  Duration? plannerStreamIdleTimeout,
  Duration? plannerStreamOverallTimeout,
  int mainFlowNetworkRetryAttempts = 5,
  String apiKey = 'test-key',
  String modelId = 'gpt-5.4',
  ModelCapabilityOverride? capabilityOverride,
  ModelBudgetRegistry? modelBudgetRegistry,
  void Function(
    String tag,
    String message, {
    LogLevel level,
    Map<String, dynamic>? data,
  })? traceEmitter,
  Duration Function(int attempt)? retryDelayBuilder,
}) async {
  SharedPreferences.setMockInitialValues({});
  final preferences = await SharedPreferences.getInstance();
  final repository = AppSettingsRepository(
    preferences,
    localDefaultsLoader: () async => LlmLocalDefaults(
      defaultProviderId: 'test-provider',
      defaultModelId: modelId,
      providers: [
        LlmProviderConfig(
          id: 'test-provider',
          name: 'Test Provider',
          apiKey: apiKey,
          baseUrl: baseUrl,
          models: [
            LlmProviderModel(
              id: modelId,
              name: modelId,
              capabilityOverride: capabilityOverride,
            ),
          ],
        ),
      ],
    ),
  );
  return ConfigurableHttpLLM(
    settingsRepository: repository,
    modelBudgetRegistry: modelBudgetRegistry,
    httpClient: httpClient,
    runtimeRegistry: runtimeRegistry,
    adapters: adapters,
    plannerRequestTimeout: plannerRequestTimeout,
    plannerStreamIdleTimeout: plannerStreamIdleTimeout,
    plannerStreamOverallTimeout: plannerStreamOverallTimeout,
    mainFlowNetworkRetryAttempts: mainFlowNetworkRetryAttempts,
    traceEmitter: traceEmitter,
    retryDelayBuilder: retryDelayBuilder,
  );
}

class _RecordingHttpClient extends http.BaseClient {
  _RecordingHttpClient({
    required FutureOr<Object> Function(http.Request request) handler,
  }) : _handler = handler;

  final FutureOr<Object> Function(http.Request request) _handler;

  http.Request? lastRequest;
  Map<String, dynamic>? lastRequestBody;
  Future<void>? abortTrigger;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request is http.AbortableRequest) abortTrigger = request.abortTrigger;
    final recordedRequest = http.Request(request.method, request.url)
      ..headers.addAll(request.headers);
    final bytes = await request.finalize().toBytes();
    recordedRequest.bodyBytes = bytes;
    lastRequest = recordedRequest;
    if (bytes.isNotEmpty) {
      lastRequestBody = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    }

    final response = await _handler(recordedRequest);
    if (response is http.StreamedResponse) {
      return http.StreamedResponse(
        response.stream,
        response.statusCode,
        contentLength: response.contentLength,
        request: request,
        headers: response.headers,
        isRedirect: response.isRedirect,
        persistentConnection: response.persistentConnection,
        reasonPhrase: response.reasonPhrase,
      );
    }
    if (response is http.Response) {
      return http.StreamedResponse(
        Stream<List<int>>.value(response.bodyBytes),
        response.statusCode,
        headers: response.headers,
        reasonPhrase: response.reasonPhrase,
        request: request,
      );
    }
    throw StateError('Unsupported test response type: ${response.runtimeType}');
  }
}

class _CountingRuntime extends ProtocolExecutionRuntime {
  _CountingRuntime({
    this.executeResult = const ProtocolExecutionResult(rawResponseJson: {}),
    ProtocolStreamExecutionResult? streamResult,
  }) : streamResult = streamResult ??
            ProtocolStreamExecutionResult(
              events: const Stream.empty(),
            );

  int executeCalls = 0;
  int streamExecuteCalls = 0;
  ProtocolRequestSpec? lastExecuteRequestSpec;
  ProtocolRequestSpec? lastStreamRequestSpec;
  final ProtocolExecutionResult executeResult;
  final ProtocolStreamExecutionResult streamResult;

  @override
  Future<ProtocolExecutionResult> execute({
    required ProtocolRequestSpec requestSpec,
    required LLMConfig runtimeConfig,
    required Duration timeout,
  }) async {
    executeCalls += 1;
    lastExecuteRequestSpec = requestSpec;
    return executeResult;
  }

  @override
  Future<ProtocolStreamExecutionResult> streamExecute({
    required ProtocolRequestSpec requestSpec,
    required LLMConfig runtimeConfig,
    required Duration idleTimeout,
    required Duration overallTimeout,
    Future<void>? abortTrigger,
  }) async {
    streamExecuteCalls += 1;
    lastStreamRequestSpec = requestSpec;
    return streamResult;
  }
}

class _FakeAdapter extends ApiStyleAdapter {
  _FakeAdapter({
    required this.style,
    required this.capabilities,
  });

  @override
  final ApiStyle style;

  @override
  final ProviderCapabilities capabilities;

  int parseDecisionCalls = 0;

  @override
  Map<String, String> buildHeaders(LLMConfig runtimeConfig) => const {};

  @override
  ProtocolRequestSpec buildChatRequestSpec({
    required List<ChatMessage> messages,
    required ChatConfig config,
    required String modelName,
    required bool stream,
    required LLMConfig runtimeConfig,
    LlmRequestOptions requestOptions = const LlmRequestOptions(),
  }) {
    return const JsonProtocolRequestSpec(payload: {}, headers: {});
  }

  @override
  Map<String, dynamic> buildChatPayload({
    required List<ChatMessage> messages,
    required ChatConfig config,
    required String modelName,
    required bool stream,
    LlmRequestOptions requestOptions = const LlmRequestOptions(),
  }) {
    return const {};
  }

  @override
  ProtocolRequestSpec buildPlannerRequestSpecFromCarriers({
    required List<PlannerContextCarrier> carriers,
    required ChatConfig config,
    required String modelName,
    required List<PlannerToolOption> availableTools,
    required bool parallelToolCalls,
    required LLMConfig runtimeConfig,
    LlmRequestOptions requestOptions = const LlmRequestOptions(),
  }) {
    return const JsonProtocolRequestSpec(payload: {}, headers: {});
  }

  @override
  Map<String, dynamic> buildPlannerPayloadFromCarriers({
    required List<PlannerContextCarrier> carriers,
    required ChatConfig config,
    required String modelName,
    required List<PlannerToolOption> availableTools,
    required bool parallelToolCalls,
    LlmRequestOptions requestOptions = const LlmRequestOptions(),
  }) {
    return const {};
  }

  @override
  String extractNonStreamText(Map<String, dynamic> payload) => '';

  @override
  Map<String, dynamic>? extractRawAssistantMessage(
    Map<String, dynamic> responsePayload,
  ) {
    return null;
  }

  @override
  Map<String, dynamic>? assembleRawFromStreamingSnapshot(
    StreamingDecisionAccumulatorSnapshot snapshot,
  ) {
    return null;
  }

  @override
  PlannerToolChoice? parsePlannerChoice(Map<String, dynamic> payload) => null;

  @override
  ModelTurnDecision? parseDecision(Map<String, dynamic> payload) {
    parseDecisionCalls += 1;
    final choices = payload['choices'];
    if (choices is List &&
        choices.isNotEmpty &&
        choices.first is Map &&
        (choices.first as Map)['message'] is Map) {
      final message = (choices.first as Map)['message'] as Map;
      final content = message['content']?.toString();
      if (content != null && content.isNotEmpty) {
        return ModelTurnDecision(
          toolCalls: const [],
          assistantMessage: content,
          providerState: const {},
          isTerminal: true,
        );
      }
    }
    return null;
  }
}

class _NonStreamingResponsesAdapter extends SdkResponsesAdapter {
  @override
  ProviderCapabilities get capabilities => const ProviderCapabilities(
        supportsPlannerStreaming: false,
        supportsParallelToolCalls: true,
        supportsImageInput: true,
        supportsPreUploadedFiles: true,
        supportsInlineBase64Images: true,
        supportsRemoteImageUrl: true,
      );

  @override
  ProtocolRequestSpec buildPlannerRequestSpecFromCarriers({
    required List<PlannerContextCarrier> carriers,
    required ChatConfig config,
    required String modelName,
    required List<PlannerToolOption> availableTools,
    required bool parallelToolCalls,
    required LLMConfig runtimeConfig,
    LlmRequestOptions requestOptions = const LlmRequestOptions(),
  }) {
    return JsonProtocolRequestSpec(
      payload: buildPlannerPayloadFromCarriers(
        carriers: carriers,
        config: config,
        modelName: modelName,
        availableTools: availableTools,
        parallelToolCalls: parallelToolCalls,
        requestOptions: requestOptions,
      ),
      headers: buildHeaders(runtimeConfig),
    );
  }
}
