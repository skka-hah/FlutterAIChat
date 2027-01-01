@Tags(['contract'])
library;

import 'dart:async';
import 'dart:convert';

import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/llm/adapters/adapter_utils.dart';
import 'package:ai_chat/models/llm/adapters/sdk_anthropic_messages_adapter.dart';
import 'package:ai_chat/models/llm/adapters/sdk_chat_completions_adapter.dart';
import 'package:ai_chat/models/llm/adapters/sdk_responses_adapter.dart';
import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/models/llm/configurable_http_llm.dart';
import 'package:ai_chat/models/llm/llm_cache_request_options.dart';
import 'package:ai_chat/models/llm/llm_cache_strategy.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/llm/llm_network_error.dart';
import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/models/llm/llm_request_options.dart';
import 'package:ai_chat/models/llm/runtime/anthropic_messages_runtime.dart';
import 'package:ai_chat/models/llm/runtime/chat_completions_stream_event_adapter.dart';
import 'package:ai_chat/models/llm/runtime/openai_responses_runtime.dart';
import 'package:ai_chat/models/llm/runtime/protocol_execution_runtime.dart';
import 'package:ai_chat/models/llm/runtime/protocol_request_spec.dart';
import 'package:ai_chat/models/llm/runtime/protocol_runtime_registry.dart';
import 'package:ai_chat/models/llm/streaming_decision_accumulator.dart';
import 'package:ai_chat/models/llm/streaming_message_event.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/llm_local_defaults.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/utils/logger.dart';
import 'package:anthropic_sdk_dart/anthropic_sdk_dart.dart' as anthropic;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:openai_dart/openai_dart.dart' as oai;
import 'package:shared_preferences/shared_preferences.dart';

import '../../testing/testing.dart';

Future<ConfigurableHttpLLM> _buildLlm({
  required String baseUrl,
  ApiStyle? apiStyle,
  http.Client? httpClient,
  ProtocolRuntimeRegistry? runtimeRegistry,
  Duration? plannerStreamIdleTimeout,
  Duration? plannerStreamProgressTimeout,
  int mainFlowNetworkRetryAttempts = 1,
  void Function(
    String tag,
    String message, {
    LogLevel level,
    Map<String, dynamic>? data,
  })? traceEmitter,
}) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final repo = AppSettingsRepository(
    prefs,
    localDefaultsLoader: () async => LlmLocalDefaults(
      defaultProviderId: 'test-provider',
      defaultModelId: 'test-model',
      providers: [
        LlmProviderConfig(
          id: 'test-provider',
          name: 'Test Provider',
          apiKey: 'test-key',
          baseUrl: baseUrl,
          apiStyle: apiStyle,
          models: const [
            LlmProviderModel(id: 'test-model', name: 'test-model'),
          ],
        ),
      ],
    ),
  );
  return ConfigurableHttpLLM(
    settingsRepository: repo,
    httpClient: httpClient,
    runtimeRegistry: runtimeRegistry,
    plannerStreamIdleTimeout: plannerStreamIdleTimeout,
    plannerStreamProgressTimeout: plannerStreamProgressTimeout,
    mainFlowNetworkRetryAttempts: mainFlowNetworkRetryAttempts,
    retryDelayBuilder: (_) => Duration.zero,
    traceEmitter: traceEmitter,
  );
}

class _StubStreamRuntime extends ProtocolExecutionRuntime {
  _StubStreamRuntime(this.streamResult);

  final ProtocolStreamExecutionResult streamResult;
  Future<void>? lastAbortTrigger;

  @override
  Future<ProtocolExecutionResult> execute({
    required ProtocolRequestSpec requestSpec,
    required LLMConfig runtimeConfig,
    required Duration timeout,
  }) =>
      throw UnimplementedError();

  @override
  Future<ProtocolStreamExecutionResult> streamExecute({
    required ProtocolRequestSpec requestSpec,
    required LLMConfig runtimeConfig,
    required Duration idleTimeout,
    Future<void>? abortTrigger,
  }) async {
    lastAbortTrigger = abortTrigger;
    return streamResult;
  }
}

void main() {
  group('Anthropic protocol fixes', () {
    test(
        'assembleRawFromStreamingSnapshot emits blocks in order with per-block thinking signature',
        () {
      const adapter = SdkAnthropicMessagesAdapter();
      final accumulator = StreamingDecisionAccumulator()
        ..consume(const StreamingMessageStartEvent(messageId: 'msg_1'))
        ..consume(const StreamingContentBlockStartEvent(
          messageId: 'msg_1',
          contentBlockId: 'b_think',
          blockType: StreamingContentBlockType.thinking,
        ))
        ..consume(const StreamingContentBlockDeltaEvent(
          messageId: 'msg_1',
          contentBlockId: 'b_think',
          deltaType: StreamingContentDeltaType.thinking,
          value: 'step-by-step',
        ))
        ..consume(const StreamingContentBlockDeltaEvent(
          messageId: 'msg_1',
          contentBlockId: 'b_think',
          deltaType: StreamingContentDeltaType.signature,
          value: 'sig_part_1_',
        ))
        ..consume(const StreamingContentBlockDeltaEvent(
          messageId: 'msg_1',
          contentBlockId: 'b_think',
          deltaType: StreamingContentDeltaType.signature,
          value: 'sig_part_2',
        ))
        ..consume(const StreamingContentBlockStartEvent(
          messageId: 'msg_1',
          contentBlockId: 'b_text',
          blockType: StreamingContentBlockType.text,
        ))
        ..consume(const StreamingContentBlockDeltaEvent(
          messageId: 'msg_1',
          contentBlockId: 'b_text',
          deltaType: StreamingContentDeltaType.text,
          value: 'Checking files.',
        ))
        ..consume(const StreamingContentBlockStartEvent(
          messageId: 'msg_1',
          contentBlockId: 'b_tool',
          blockType: StreamingContentBlockType.toolUse,
          toolUseId: 'toolu_1',
          toolName: 'read_file',
        ))
        ..consume(const StreamingContentBlockDeltaEvent(
          messageId: 'msg_1',
          contentBlockId: 'b_tool',
          deltaType: StreamingContentDeltaType.inputJson,
          value: '{"path":"/workspaces/.default/a.txt"}',
        ));

      final raw =
          adapter.assembleRawFromStreamingSnapshot(accumulator.currentSnapshot());
      expect(raw, isNotNull);
      expect(raw!['role'], 'assistant');
      expect(raw['content'], [
        {
          'type': 'thinking',
          'thinking': 'step-by-step',
          'signature': 'sig_part_1_sig_part_2',
        },
        {'type': 'text', 'text': 'Checking files.'},
        {
          'type': 'tool_use',
          'id': 'toolu_1',
          'name': 'read_file',
          'input': {'path': '/workspaces/.default/a.txt'},
        },
      ]);
    });

    test(
        'AnthropicMessagesRuntime merges message_start + message_delta usage and detects max_tokens',
        () async {
      final sseBody = [
        'event: message_start\n',
        'data: ${jsonEncode({
          'type': 'message_start',
          'message': {
            'id': 'msg_usage_1',
            'type': 'message',
            'role': 'assistant',
            'model': 'claude-sonnet-4-6',
            'content': const <Map<String, dynamic>>[],
            'stop_reason': null,
            'stop_sequence': null,
            'usage': {
              'input_tokens': 120,
              'output_tokens': 1,
              'cache_read_input_tokens': 80,
              'cache_creation_input_tokens': 20,
            },
          },
        })}\n\n',
        'event: content_block_start\n',
        'data: ${jsonEncode({
          'type': 'content_block_start',
          'index': 0,
          'content_block': {'type': 'text', 'text': ''},
        })}\n\n',
        'event: content_block_delta\n',
        'data: ${jsonEncode({
          'type': 'content_block_delta',
          'index': 0,
          'delta': {'type': 'text_delta', 'text': 'partial'},
        })}\n\n',
        'event: message_delta\n',
        'data: ${jsonEncode({
          'type': 'message_delta',
          'delta': {'stop_reason': 'max_tokens', 'stop_sequence': null},
          'usage': {'output_tokens': 4096},
        })}\n\n',
        'event: message_stop\n',
        'data: ${jsonEncode({'type': 'message_stop'})}\n\n',
      ].join();

      final client = FakeHttpClient(
        streamedHandler: (_) async => http.StreamedResponse(
          Stream.value(utf8.encode(sseBody)),
          200,
          headers: const {'content-type': 'text/event-stream; charset=utf-8'},
        ),
      );
      final runtime = AnthropicMessagesRuntime(httpClient: client);
      final result = await runtime.streamExecute(
        requestSpec: AnthropicMessagesRequestSpec(
          request: anthropic.MessageCreateRequest.fromJson(const {
            'model': 'claude-sonnet-4-6',
            'max_tokens': 4096,
            'messages': [
              {'role': 'user', 'content': 'hello'},
            ],
          }),
        ),
        runtimeConfig: const LLMConfig(
          apiKey: 'k',
          apiUrl: 'https://anthropic.example/v1/messages',
          model: 'claude-sonnet-4-6',
          apiStyle: ApiStyle.anthropicMessages,
        ),
        idleTimeout: const Duration(seconds: 2),
      );

      await result.events.toList();
      expect(result.termination, ProtocolStreamTermination.outputLength);
      expect(result.cacheUsage?.inputTokens, 120);
      expect(result.cacheUsage?.outputTokens, 4096);
      expect(result.cacheUsage?.cacheReadInputTokens, 80);
      expect(result.cacheUsage?.cacheWriteInputTokens, 20);
    });

    test(
        'buildPlannerPayloadFromCarriers applies Anthropic cache hints and parseDecision preserves pre-tool text',
        () {
      const adapter = SdkAnthropicMessagesAdapter();
      final payload = adapter.buildPlannerPayloadFromCarriers(
        carriers: const [
          SyntheticCarrier.system('Stable system prefix'),
          SyntheticCarrier.user('Hi'),
        ],
        config: ChatConfig(systemPrompt: ''),
        modelName: 'claude-sonnet-4-6',
        availableTools: const [],
        parallelToolCalls: true,
        requestOptions: const LlmRequestOptions(
          cache: LlmCacheRequestOptions(
            strategy: LlmCacheStrategy.providerHints,
            markStableSystemPrefix: true,
          ),
        ),
      );
      expect(payload['system'], [
        {
          'type': 'text',
          'text': 'Stable system prefix',
          'cache_control': {'type': 'ephemeral'},
        },
      ]);

      final decision = adapter.parseDecision({
        'id': 'msg_tool_with_text',
        'role': 'assistant',
        'content': [
          {'type': 'text', 'text': 'Let me look that up first.'},
          {
            'type': 'tool_use',
            'id': 'toolu_9',
            'name': 'web_search',
            'input': {'query': 'flutter'},
          },
        ],
      });
      expect(decision, isNotNull);
      expect(decision!.toolCalls, hasLength(1));
      expect(decision.assistantMessage, 'Let me look that up first.');
      expect(decision.isTerminal, isFalse);
    });
  });

  group('OpenAI Responses, Chat Completions & adapter_utils fixes', () {
    test('decodeToolArguments treats empty string as {} and invalid JSON as null',
        () {
      expect(decodeToolArguments(''), const <String, dynamic>{});
      expect(decodeToolArguments('   '), const <String, dynamic>{});
      expect(decodeToolArguments('{not-json'), isNull);
      expect(decodeToolArguments('{"a":1}'), const {'a': 1});
    });

    test(
        'SdkResponsesAdapter and SdkChatCompletionsAdapter normalize blank tool args to {} and use runtime image ref',
        () {
      const responsesAdapter = SdkResponsesAdapter();
      const chatAdapter = SdkChatCompletionsAdapter();
      const snapshot = StreamingDecisionAccumulatorSnapshot(
        messageId: 'm1',
        providerState: {},
        blocks: [
          StreamingContentBlockSnapshot(
            contentBlockId: 'b1',
            type: StreamingContentBlockType.toolUse,
            toolUseId: 'call_empty',
            toolName: 'list_files',
            text: '   ',
            isStopped: true,
          ),
        ],
      );

      final rawResponses =
          responsesAdapter.assembleRawFromStreamingSnapshot(snapshot);
      expect(
        (rawResponses!['output'] as List).single['arguments'],
        '{}',
      );
      final rawChat = chatAdapter.assembleRawFromStreamingSnapshot(snapshot);
      expect(
        (rawChat!['tool_calls'] as List).single['function']['arguments'],
        '{}',
      );

      final replayPayload = responsesAdapter.buildPlannerPayloadFromCarriers(
        carriers: [
          SyntheticCarrier.user(
            'look',
            attachments: [
              ChatAttachment.image(
                localId: 'img-1',
                fileName: 'a.png',
                mimeType: 'image/png',
                status: ChatAttachmentStatus.ready,
                providerFileRefJson: const {
                  'data_url': 'data:image/png;base64,AAAA',
                },
              ),
            ],
          ),
          const RawAssistantCarrier(
            apiStyle: ChatTurnProviderStyle.openaiResponses,
            rawJson: {
              'output': [
                {
                  'type': 'function_call',
                  'call_id': 'call_empty',
                  'name': 'list_files',
                  'arguments': '',
                },
              ],
            },
          ),
        ],
        config: ChatConfig(systemPrompt: ''),
        modelName: 'gpt-5.4',
        availableTools: const [],
        parallelToolCalls: true,
      );
      final input = replayPayload['input'] as List;
      final userContent = (input[0] as Map)['content'] as List;
      expect(
        userContent.any((part) =>
            part is Map &&
            part['type'] == 'input_image' &&
            part['image_url'] == 'data:image/png;base64,AAAA'),
        isTrue,
      );
      expect((input[1] as Map)['arguments'], '{}');
    });

    test(
        'OpenAiResponsesRuntime emits fallback tool args on response.output_item.done and preserves injected client',
        () async {
      final sseBody = [
        'data: ${jsonEncode({
          'type': 'response.output_item.added',
          'output_index': 0,
          'item': {
            'id': 'fc_1',
            'call_id': 'call_done_only',
            'type': 'function_call',
            'name': 'read_file',
            'arguments': '',
          },
        })}\n\n',
        'data: ${jsonEncode({
          'type': 'response.output_item.done',
          'output_index': 0,
          'item': {
            'id': 'fc_1',
            'call_id': 'call_done_only',
            'type': 'function_call',
            'name': 'read_file',
            'arguments': '{"path":"/workspaces/.default/readme.md"}',
          },
        })}\n\n',
        'data: ${jsonEncode({
          'type': 'response.completed',
          'response': {
            'id': 'resp_done_only',
            'object': 'response',
            'status': 'completed',
            'output': const <Map<String, dynamic>>[],
          },
        })}\n\n',
      ].join();

      final client = FakeHttpClient(
        streamedHandler: (_) async => http.StreamedResponse(
          Stream.value(utf8.encode(sseBody)),
          200,
          headers: const {'content-type': 'text/event-stream; charset=utf-8'},
        ),
      );
      final runtime = OpenAiResponsesRuntime(httpClient: client);
      final streamResult = await runtime.streamExecute(
        requestSpec: const ResponsesRequestSpec(
          request: oai.CreateResponseRequest(
            model: 'gpt-5.4',
            input: oai.ResponseInput.text('read'),
          ),
        ),
        runtimeConfig: const LLMConfig(
          apiKey: 'k',
          apiUrl: 'https://responses.example/v1',
          model: 'gpt-5.4',
          apiStyle: ApiStyle.responses,
        ),
        idleTimeout: const Duration(seconds: 2),
      );

      final accumulator = StreamingDecisionAccumulator();
      await for (final event in streamResult.events) {
        accumulator.consume(event);
      }
      final decision = accumulator.buildDecision();
      expect(decision?.toolCalls, hasLength(1));
      expect(decision!.toolCalls.single.providerCallId, 'call_done_only');
      expect(
        decision.toolCalls.single.arguments,
        const {'path': '/workspaces/.default/readme.md'},
      );

      // Non-streaming execute must NOT close caller-injected http.Client.
      final executeClient = FakeHttpClient()
        ..enqueueJson({
          'id': 'resp_sync',
          'object': 'response',
          'created_at': 1,
          'status': 'completed',
          'model': 'gpt-5.4',
          'output': [
            {
              'id': 'msg_1',
              'type': 'message',
              'role': 'assistant',
              'status': 'completed',
              'content': [
                {'type': 'output_text', 'text': 'hello'},
              ],
            },
          ],
        });
      final syncRuntime = OpenAiResponsesRuntime(httpClient: executeClient);
      await syncRuntime.execute(
        requestSpec: const ResponsesRequestSpec(
          request: oai.CreateResponseRequest(
            model: 'gpt-5.4',
            input: oai.ResponseInput.text('hi'),
          ),
        ),
        runtimeConfig: const LLMConfig(
          apiKey: 'k',
          apiUrl: 'https://responses.example/v1',
          model: 'gpt-5.4',
          apiStyle: ApiStyle.responses,
        ),
        timeout: const Duration(seconds: 2),
      );
      expect(executeClient.isClosed, isFalse);
    });

    test(
        'ChatCompletionsStreamEventAdapter + StreamingDecisionAccumulator key tool blocks by index and backfill metadata',
        () async {
      const adapter = ChatCompletionsStreamEventAdapter();
      final events = await adapter.adapt(Stream.fromIterable([
        {
          'id': 'chatcmpl_idx',
          'choices': [
            {
              'delta': {
                'tool_calls': [
                  {
                    'index': 0,
                    'function': {'arguments': '{"query":'},
                  },
                ],
              },
            },
          ],
        },
        {
          'id': 'chatcmpl_idx',
          'choices': [
            {
              'delta': {
                'tool_calls': [
                  {
                    'index': 0,
                    'id': 'call_late_1',
                    'function': {'name': 'web_search', 'arguments': '"dart"}'},
                  },
                ],
              },
            },
          ],
        },
      ])).toList();

      final accumulator = StreamingDecisionAccumulator();
      for (final event in events) {
        accumulator.consume(event);
      }
      final decision = accumulator.buildDecision();
      expect(decision, isNotNull);
      expect(decision!.toolCalls, hasLength(1));
      expect(decision.toolCalls.single.providerCallId, 'call_late_1');
      expect(decision.toolCalls.single.toolName, 'web_search');
      expect(decision.toolCalls.single.arguments, const {'query': 'dart'});
    });
  });

  group('ConfigurableHttpLLM fixes', () {
    test('non-SSE streaming fallback attaches raw_assistant_message', () async {
      final client = FakeHttpClient()
        ..enqueueJson({
          'id': 'chatcmpl_fallback',
          'choices': [
            {
              'message': {
                'role': 'assistant',
                'content': 'Done via JSON fallback',
              },
            },
          ],
        });
      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1/chat/completions',
        apiStyle: ApiStyle.chatCompletions,
        httpClient: client,
      );

      final decision = await llm.planTurnDecision(
        carriers: const [SyntheticCarrier.user('hello')],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
        config: ChatConfig(systemPrompt: ''),
        availableTools: const [],
      );

      expect(decision, isNotNull);
      expect(decision!.assistantMessage, 'Done via JSON fallback');
      expect(decision.providerState['raw_assistant_message'], {
        'role': 'assistant',
        'content': 'Done via JSON fallback',
      });
    });

    test('streaming usage merges non-null fields across events', () async {
      final doneEvents = <Map<String, dynamic>>[];
      final runtime = _StubStreamRuntime(
        ProtocolStreamExecutionResult(
          events: Stream.fromIterable(const [
            StreamingMessageStartEvent(
              messageId: 'm_u',
              providerMetadata: {
                '_usage': {'input_tokens': 500, 'cache_read_input_tokens': 300},
              },
            ),
            StreamingContentBlockStartEvent(
              messageId: 'm_u',
              contentBlockId: 't1',
              blockType: StreamingContentBlockType.text,
            ),
            StreamingContentBlockDeltaEvent(
              messageId: 'm_u',
              contentBlockId: 't1',
              deltaType: StreamingContentDeltaType.text,
              value: 'ok',
            ),
            StreamingMessageStartEvent(
              messageId: 'm_u',
              providerMetadata: {
                '_usage': {'output_tokens': 77},
              },
            ),
            StreamingMessageStopEvent(messageId: 'm_u'),
          ]),
        ),
      );
      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1/chat/completions',
        apiStyle: ApiStyle.chatCompletions,
        runtimeRegistry: ProtocolRuntimeRegistry(
          runtimes: {ApiStyle.chatCompletions: runtime},
        ),
        traceEmitter: (tag, message, {level = LogLevel.info, data}) {
          if (message == 'llm.request.done' && data != null) {
            doneEvents.add(data);
          }
        },
      );

      await llm.planTurnDecision(
        carriers: const [SyntheticCarrier.user('hi')],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
        config: ChatConfig(systemPrompt: ''),
        availableTools: const [],
      );

      expect(doneEvents, hasLength(1));
      expect(doneEvents.single['inputTokens'], 500);
      expect(doneEvents.single['cacheReadInputTokens'], 300);
      expect(doneEvents.single['outputTokens'], 77);
    });

    test('summarizeConversation preserves User/Assistant speaker attribution',
        () async {
      Map<String, dynamic>? sentBody;
      final client = FakeHttpClient(
        handler: (request) async {
          sentBody =
              jsonDecode((request as http.Request).body) as Map<String, dynamic>;
          return http.Response(
            jsonEncode({
              'choices': [
                {
                  'message': {'role': 'assistant', 'content': 'summary'},
                },
              ],
            }),
            200,
            headers: const {'content-type': 'application/json'},
          );
        },
      );
      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1/chat/completions',
        apiStyle: ApiStyle.chatCompletions,
        httpClient: client,
      );

      await llm.summarizeConversation([
        ChatMessage(text: 'What is Dart?', role: MessageRole.user),
        ChatMessage(text: 'A client-optimized language.', role: MessageRole.assistant),
      ]);

      final messages = (sentBody!['messages'] as List).cast<Map>();
      expect(messages[1]['content'], 'User: What is Dart?');
      expect(
        messages[2]['content'],
        'Assistant: A client-optimized language.',
      );
    });

    test(
        'streaming planner fails on idle timeout with outer LlmTimeoutException diagnostics',
        () async {
      final stalled = Completer<void>();
      addTearDown(() {
        if (!stalled.isCompleted) stalled.complete();
      });
      final firstChunk = jsonEncode({
        'id': 'chatcmpl_idle',
        'choices': [
          {
            'delta': {'content': '最'},
          },
        ],
      });
      final client = FakeHttpClient(
        streamedHandler: (_) async => http.StreamedResponse(
          (() async* {
            yield utf8.encode('data: $firstChunk\n\n');
            await stalled.future;
          })(),
          200,
          headers: const {'content-type': 'text/event-stream; charset=utf-8'},
        ),
      );
      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1/chat/completions',
        apiStyle: ApiStyle.chatCompletions,
        httpClient: client,
        plannerStreamIdleTimeout: const Duration(milliseconds: 30),
        plannerStreamProgressTimeout: const Duration(milliseconds: 300),
      );

      await expectLater(
        () => llm.planTurnDecision(
          carriers: const [SyntheticCarrier.user('直接回答')],
          activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
          currentTurnRunning: false,
          config: ChatConfig(systemPrompt: ''),
          availableTools: const [],
        ),
        throwsA(
          isA<LlmTimeoutException>()
              .having((e) => e.message, 'message',
                  contains('planner stream idle timeout'))
              .having((e) => e.hasReceivedContent, 'hasReceivedContent', isTrue),
        ),
      );
    });

    test('metadata-only stream cannot keep the progress watchdog alive',
        () async {
      final runtime = _StubStreamRuntime(
        ProtocolStreamExecutionResult(
          events: (() async* {
            for (var i = 0; i < 20; i++) {
              yield const StreamingMessageStartEvent(messageId: 'heartbeat');
              // allow-real-delay: drives real-time heartbeat ticks against the progress watchdog Timer.
              await Future<void>.delayed(const Duration(milliseconds: 10));
            }
          })(),
        ),
      );
      final llm = await _buildLlm(
        baseUrl: 'https://planner.example/v1/chat/completions',
        apiStyle: ApiStyle.chatCompletions,
        runtimeRegistry: ProtocolRuntimeRegistry(
          runtimes: {ApiStyle.chatCompletions: runtime},
        ),
        plannerStreamIdleTimeout: const Duration(milliseconds: 200),
        plannerStreamProgressTimeout: const Duration(milliseconds: 50),
      );

      await expectLater(
        llm.planTurnDecision(
          carriers: const [SyntheticCarrier.user('answer')],
          activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
          currentTurnRunning: false,
          config: ChatConfig(systemPrompt: ''),
          availableTools: const [],
        ),
        throwsA(isA<TimeoutException>()),
      );
      await runtime.lastAbortTrigger!.timeout(const Duration(seconds: 1));
    });
  });
}
