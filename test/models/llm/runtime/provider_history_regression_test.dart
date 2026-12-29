import 'dart:convert';

import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/llm/runtime/anthropic_stream_event_adapter.dart';
import 'package:ai_chat/models/llm/runtime/chat_completions_stream_event_adapter.dart';
import 'package:ai_chat/models/llm/runtime/openai_chat_completions_runtime.dart';
import 'package:ai_chat/models/llm/runtime/openai_responses_runtime.dart';
import 'package:ai_chat/models/llm/runtime/protocol_request_spec.dart';
import 'package:ai_chat/models/llm/streaming_decision_accumulator.dart';
import 'package:ai_chat/models/llm/streaming_message_event.dart';
import 'package:anthropic_sdk_dart/anthropic_sdk_dart.dart' as anthropic;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openai_dart/openai_dart.dart' as oai;

void main() {
  test(
      'SDK execution preserves prefixed full endpoints without duplicating paths',
      () async {
    final requests = <String>[];
    const base = 'https://gateway.example/proxy/v1';
    const chat = '$base/chat/completions';
    const responses = '$base/responses';
    MockClient recordingClient(Map<String, dynamic> payload) =>
        MockClient((request) async {
          requests.add(request.url.toString());
          return http.Response(jsonEncode(payload), 200,
              headers: {'content-type': 'application/json'});
        });
    const model = 'offline-model';
    const timeout = Duration(seconds: 1);
    await OpenAiChatCompletionsRuntime(
      httpClient: recordingClient({
        'id': 'test-chat',
        'object': 'chat.completion',
        'created': 10000,
        'model': model,
        'choices': [
          {
            'index': 0,
            'message': {'role': 'assistant', 'content': 'ok'},
            'finish_reason': 'stop',
          },
        ],
      }),
    ).execute(
      requestSpec: ChatCompletionsRequestSpec(
        request: oai.ChatCompletionCreateRequest.fromJson({
          'model': model,
          'messages': [
            {'role': 'user', 'content': 'hi'},
          ],
        }),
      ),
      runtimeConfig: const LLMConfig(apiUrl: chat, apiKey: 'k', model: model),
      timeout: timeout,
    );
    await OpenAiResponsesRuntime(
      httpClient: recordingClient({
        'id': 'test-response',
        'object': 'response',
        'created_at': 10000,
        'status': 'completed',
        'model': model,
        'output': [],
      }),
    ).execute(
      requestSpec: ResponsesRequestSpec(
        request: oai.CreateResponseRequest(
          model: model,
          input: const oai.ResponseInput.text('hello'),
        ),
      ),
      runtimeConfig:
          const LLMConfig(apiUrl: responses, apiKey: 'k', model: model),
      timeout: timeout,
    );
    expect(requests, [chat, responses]);
  });

  test('Anthropic partial JSON preserves whitespace at chunk boundaries',
      () async {
    final accumulator = StreamingDecisionAccumulator();
    final events = const AnthropicStreamEventAdapter().adaptPreview(
      Stream<anthropic.MessageStreamEvent>.fromIterable(const [
        anthropic.ContentBlockStartEvent(
          index: 1,
          contentBlock:
              anthropic.ToolUseBlock(id: 'a', name: 'Write', input: {}),
        ),
        anthropic.ContentBlockDeltaEvent(
          index: 1,
          delta: anthropic.InputJsonDelta('{"content":"A '),
        ),
        anthropic.ContentBlockDeltaEvent(
          index: 1,
          delta: anthropic.InputJsonDelta('  '),
        ),
        anthropic.ContentBlockDeltaEvent(
          index: 1,
          delta: anthropic.InputJsonDelta(' B"}'),
        ),
        anthropic.ContentBlockStopEvent(index: 1),
        anthropic.MessageStopEvent(),
      ]),
    );
    await events.forEach(accumulator.consume);
    final call = accumulator.buildDecision()!.toolCalls.single;
    expect(call.providerCallId, 'a');
    expect(call.arguments['content'], 'A    B');
  });

  test('interleaved argument fragments follow provider indices across chunks',
      () async {
    Map<String, dynamic> fragment(int index, String json, {String? id}) => {
          'index': index,
          if (id != null) 'id': id,
          'function': {
            if (id != null) 'name': 'Read',
            'arguments': json,
          }
        };
    final chunks = [
      [
        fragment(0, '{"file_path":"a', id: 'first'),
        fragment(1, '{"file_path":"b', id: 'second'),
      ],
      [fragment(1, '.txt"}')],
      [fragment(0, '.md"}')],
    ];
    final accumulator = StreamingDecisionAccumulator();
    await const ChatCompletionsStreamEventAdapter()
        .adapt(
          Stream.fromIterable([
            for (final chunk in chunks)
              {
                'id': 'msg',
                'choices': [
                  {
                    'delta': {'tool_calls': chunk},
                  },
                ],
              },
          ]),
        )
        .forEach(accumulator.consume);
    accumulator.consume(const StreamingMessageStopEvent(messageId: 'msg'));
    final calls = accumulator.buildDecision()!.toolCalls;
    expect(calls.map((c) => c.providerCallId), ['first', 'second']);
    expect(calls.map((c) => c.arguments['file_path']), ['a.md', 'b.txt']);
  });
}
