import 'dart:async';
import 'dart:convert';

import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/llm/adapters/gemini_generate_content_adapter.dart';
import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/models/llm/configurable_http_llm.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/llm/llm_network_error.dart';
import 'package:ai_chat/models/llm/runtime/gemini_generate_content_runtime.dart';
import 'package:ai_chat/models/llm/runtime/protocol_execution_runtime.dart';
import 'package:ai_chat/models/llm/runtime/protocol_request_spec.dart';
import 'package:ai_chat/models/llm/streaming_decision_accumulator.dart';
import 'package:ai_chat/models/llm/streaming_message_event.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const runtimeConfig = LLMConfig(
    apiKey: 'gm-secret-key',
    apiUrl: 'https://generativelanguage.googleapis.com',
    model: 'gemini-2.5-pro',
    apiStyle: ApiStyle.geminiGenerateContent,
  );

  group('GeminiGenerateContentRuntime.execute', () {
    test('POSTs JSON to :generateContent and extracts usageMetadata', () async {
      Uri? capturedUri;
      Map<String, String>? capturedHeaders;

      final client = MockClient((request) async {
        capturedUri = request.url;
        capturedHeaders = request.headers;
        return http.Response(
          jsonEncode({
            'responseId': 'resp_1',
            'candidates': [
              {
                'finishReason': 'STOP',
                'content': {
                  'role': 'model',
                  'parts': [
                    {'text': 'Hello from Gemini'},
                  ],
                },
              },
            ],
            'usageMetadata': {
              'promptTokenCount': 250,
              'candidatesTokenCount': 35,
              'thoughtsTokenCount': 15,
              'cachedContentTokenCount': 100,
            },
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      final runtime = GeminiGenerateContentRuntime(httpClient: client);
      final result = await runtime.execute(
        requestSpec: const JsonProtocolRequestSpec(
          payload: {
            'contents': [
              {
                'role': 'user',
                'parts': [
                  {'text': 'Hi'},
                ],
              },
            ],
          },
          headers: {
            'Content-Type': 'application/json',
            'x-goog-api-key': 'gm-secret-key',
          },
        ),
        runtimeConfig: runtimeConfig,
        timeout: const Duration(seconds: 10),
      );

      expect(
        capturedUri.toString(),
        'https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-pro:generateContent',
      );
      expect(capturedHeaders?['x-goog-api-key'], 'gm-secret-key');
      expect(result.cacheUsage?.inputTokens, 250);
      expect(result.cacheUsage?.outputTokens, 50);
      expect(result.cacheUsage?.cachedInputTokens, 100);
      expect(
        const GeminiGenerateContentAdapter()
            .extractNonStreamText(result.rawResponseJson),
        'Hello from Gemini',
      );
    });

    test('throws structured LlmNetworkException on HTTP 400 error', () async {
      final client = MockClient(
        (_) async => http.Response(
          jsonEncode({
            'error': {
              'code': 400,
              'message': 'Invalid request payload',
            },
          }),
          400,
          headers: {'content-type': 'application/json'},
        ),
      );
      final runtime = GeminiGenerateContentRuntime(httpClient: client);

      await expectLater(
        runtime.execute(
          requestSpec: const JsonProtocolRequestSpec(payload: {}, headers: {}),
          runtimeConfig: runtimeConfig,
          timeout: const Duration(seconds: 10),
        ),
        throwsA(
          isA<LlmNetworkException>()
              .having((e) => e.httpStatus, 'httpStatus', 400)
              .having(
                (e) => e.serverMessage,
                'serverMessage',
                contains('Invalid request payload'),
              ),
        ),
      );
    });
  });

  group('GeminiGenerateContentRuntime.streamExecute', () {
    test(
        'streams SSE reasoning, text, toolCall with signature, and usage into '
        'StreamingDecisionAccumulator and raw model snapshot', () async {
      Uri? capturedUri;
      final sseLines = <String>[
        'data: ${jsonEncode({
          'responseId': 'resp_sse_1',
          'candidates': [
            {
              'content': {
                'role': 'model',
                'parts': [
                  {
                    'text': 'Analyzing chart...',
                    'thought': true,
                    'thoughtSignature': 'sig-thought-1',
                  },
                ],
              },
            },
          ],
        })}\n\n',
        'data: ${jsonEncode({
          'responseId': 'resp_sse_1',
          'candidates': [
            {
              'content': {
                'role': 'model',
                'parts': [
                  {'text': 'I will inspect '},
                ],
              },
            },
          ],
        })}\n\n',
        'data: ${jsonEncode({
          'responseId': 'resp_sse_1',
          'candidates': [
            {
              'content': {
                'role': 'model',
                'parts': [
                  {'text': 'the workspace file.'},
                  {
                    'functionCall': {
                      'name': 'Read',
                      'args': {'path': '/workspaces/.default/a.png'},
                    },
                    'thoughtSignature': 'sig-fc-1',
                  },
                ],
              },
              'finishReason': 'STOP',
            },
          ],
          'usageMetadata': {
            'promptTokenCount': 310,
            'candidatesTokenCount': 42,
            'cachedContentTokenCount': 128,
          },
        })}\n\n',
      ];

      final client = MockClient.streaming((request, _) async {
        capturedUri = request.url;
        return http.StreamedResponse(
          Stream<List<int>>.fromIterable(
            sseLines.map(utf8.encode),
          ),
          200,
          headers: {'content-type': 'text/event-stream; charset=utf-8'},
        );
      });

      final runtime = GeminiGenerateContentRuntime(httpClient: client);
      final streamResult = await runtime.streamExecute(
        requestSpec: const JsonProtocolRequestSpec(
          payload: {'contents': []},
          headers: {'x-goog-api-key': 'gm-secret-key'},
        ),
        runtimeConfig: runtimeConfig,
        idleTimeout: const Duration(seconds: 10),
      );

      expect(
        capturedUri.toString(),
        'https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-pro:streamGenerateContent?alt=sse',
      );

      final accumulator = StreamingDecisionAccumulator();
      final events = await streamResult.events.toList();
      for (final event in events) {
        accumulator.consume(event);
      }

      expect(events.first, isA<StreamingMessageStartEvent>());
      expect(events.last, isA<StreamingMessageStopEvent>());
      expect(streamResult.cacheUsage?.inputTokens, 310);
      expect(streamResult.cacheUsage?.outputTokens, 42);
      expect(streamResult.cacheUsage?.cachedInputTokens, 128);
      expect(streamResult.termination, isNull);

      final decision = accumulator.buildDecision()!;
      expect(decision.isTerminal, isFalse);
      expect(decision.visibleReasoning, 'Analyzing chart...');
      expect(decision.assistantMessage, 'I will inspect the workspace file.');
      expect(decision.toolCalls, hasLength(1));
      expect(decision.toolCalls.single.providerCallId, 'gemini_call_0');
      expect(decision.toolCalls.single.toolName, 'Read');
      expect(
        decision.toolCalls.single.arguments,
        {'path': '/workspaces/.default/a.png'},
      );

      final raw = const GeminiGenerateContentAdapter()
          .assembleRawFromStreamingSnapshot(accumulator.currentSnapshot())!;
      expect(raw['role'], 'model');
      final parts = raw['parts'] as List;
      expect(parts, hasLength(3));
      expect((parts[0] as Map)['thought'], isTrue);
      expect((parts[0] as Map)['thoughtSignature'], 'sig-thought-1');
      expect((parts[1] as Map)['text'], 'I will inspect the workspace file.');
      expect((parts[2] as Map)['thoughtSignature'], 'sig-fc-1');
    });

    test('marks outputLength termination on MAX_TOKENS and handles JSON fallback',
        () async {
      final sseClient = MockClient.streaming((_, __) async {
        final chunk = jsonEncode({
          'responseId': 'resp_max',
          'candidates': [
            {
              'content': {
                'role': 'model',
                'parts': [
                  {'text': 'Truncated...'},
                ],
              },
              'finishReason': 'MAX_TOKENS',
            },
          ],
        });
        return http.StreamedResponse(
          Stream<List<int>>.value(utf8.encode('data: $chunk\n\n')),
          200,
          headers: {'content-type': 'text/event-stream'},
        );
      });

      final sseRuntime = GeminiGenerateContentRuntime(httpClient: sseClient);
      final sseResult = await sseRuntime.streamExecute(
        requestSpec: const JsonProtocolRequestSpec(payload: {}, headers: {}),
        runtimeConfig: runtimeConfig,
        idleTimeout: const Duration(seconds: 10),
      );
      await sseResult.events.drain<void>();
      expect(sseResult.termination, ProtocolStreamTermination.outputLength);

      final fallbackClient = MockClient.streaming((_, __) async {
        return http.StreamedResponse(
          Stream<List<int>>.value(
            utf8.encode(
              jsonEncode({
                'candidates': [
                  {
                    'content': {
                      'role': 'model',
                      'parts': [
                        {'text': 'Non-SSE body'},
                      ],
                    },
                  },
                ],
              }),
            ),
          ),
          200,
          headers: {'content-type': 'application/json'},
        );
      });
      final fallbackRuntime =
          GeminiGenerateContentRuntime(httpClient: fallbackClient);
      final fallbackResult = await fallbackRuntime.streamExecute(
        requestSpec: const JsonProtocolRequestSpec(payload: {}, headers: {}),
        runtimeConfig: runtimeConfig,
        idleTimeout: const Duration(seconds: 10),
      );
      expect(fallbackResult.nonStreamingFallbackJson, isNotNull);
      expect(
        const GeminiGenerateContentAdapter()
            .extractNonStreamText(fallbackResult.nonStreamingFallbackJson!),
        'Non-SSE body',
      );
    });
  });

  group('ConfigurableHttpLLM Gemini end-to-end wiring', () {
    test('executes planner streaming decision and summary task via Gemini',
        () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final settingsRepo = AppSettingsRepository(prefs);

      final requestedUris = <String>[];
      final client = MockClient.streaming((request, _) async {
        requestedUris.add(request.url.toString());
        if (request.url.path.endsWith(':streamGenerateContent')) {
          final sse = 'data: ${jsonEncode({
            'responseId': 'resp_e2e_1',
            'candidates': [
              {
                'content': {
                  'role': 'model',
                  'parts': [
                    {'text': 'Gemini final answer'},
                  ],
                },
                'finishReason': 'STOP',
              },
            ],
            'usageMetadata': {
              'promptTokenCount': 50,
              'candidatesTokenCount': 10,
            },
          })}\n\n';
          return http.StreamedResponse(
            Stream<List<int>>.value(utf8.encode(sse)),
            200,
            headers: {'content-type': 'text/event-stream'},
          );
        }
        return http.StreamedResponse(
          Stream<List<int>>.value(
            utf8.encode(
              jsonEncode({
                'candidates': [
                  {
                    'content': {
                      'role': 'model',
                      'parts': [
                        {'text': 'Concise Gemini Title'},
                      ],
                    },
                  },
                ],
              }),
            ),
          ),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      final llm = ConfigurableHttpLLM(
        settingsRepository: settingsRepo,
        httpClient: client,
      );
      final config = ChatConfig(
        systemPrompt: 'You are helpful.',
        runtimeConfigOverride: runtimeConfig,
        sideRuntimeConfigOverride: runtimeConfig,
      );

      final decision = await llm.planTurnDecision(
        carriers: const [SyntheticCarrier.user('Say hi')],
        config: config,
        availableTools: const [],
        activeApiStyle: ChatTurnProviderStyle.geminiGenerateContent,
        currentTurnRunning: true,
      );

      expect(decision?.isTerminal, isTrue);
      expect(decision?.assistantMessage, 'Gemini final answer');
      expect(
        requestedUris.first,
        'https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-pro:streamGenerateContent?alt=sse',
      );

      final summary = await llm.summarizeConversationWithConfig(
        [ChatMessage(text: 'Hello', role: MessageRole.user)],
        config: config,
      );
      expect(summary, 'Concise Gemini Title');
      expect(
        requestedUris.last,
        'https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-pro:generateContent',
      );
    });
  });
}
