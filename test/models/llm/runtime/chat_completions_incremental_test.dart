import 'dart:async';
import 'dart:convert';

import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/llm/configurable_http_llm.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/llm/runtime/openai_chat_completions_runtime.dart';
import 'package:ai_chat/models/llm/runtime/protocol_execution_runtime.dart';
import 'package:ai_chat/models/llm/runtime/protocol_request_spec.dart';
import 'package:ai_chat/models/llm/streaming_decision_accumulator.dart';
import 'package:ai_chat/models/llm/streaming_message_event.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/utils/logger.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:openai_dart/openai_dart.dart' as oai;
import 'package:shared_preferences/shared_preferences.dart';

const _config = LLMConfig(
  apiKey: 'offline',
  apiUrl: 'https://example.org/v1/chat/completions',
  model: 'offline-model',
);

void main() {
  group('Chat Completions SSE', _runtimeTests);

  test('active deltas reset the planner idle timer and deliver usage',
      () async {
    SharedPreferences.setMockInitialValues({});
    final client = _ControlledClient();
    final trace = <String, Map<String, dynamic>>{};
    final preview = StreamController<String>();
    final deltas = StreamIterator(preview.stream);
    final llm = ConfigurableHttpLLM(
      settingsRepository: AppSettingsRepository(
        await SharedPreferences.getInstance(),
        localDefaultsLoader: () async => null,
      ),
      httpClient: client,
      plannerStreamIdleTimeout: const Duration(seconds: 1),
      mainFlowNetworkRetryAttempts: 1,
      traceEmitter: (tag, name, {level = LogLevel.info, data}) {
        trace[name] = data ?? const {};
      },
    );
    final decision = llm.planTurnDecision(
      carriers: const [SyntheticCarrier.user('test')],
      activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
      currentTurnRunning: true,
      config: ChatConfig(
        systemPrompt: '',
        runtimeConfigOverride: _config,
        onPlannerRuntimeStream: (event) {
          if (event is StreamingContentBlockDeltaEvent) {
            preview.add(event.value);
          }
        },
      ),
      availableTools: const [],
    );
    // Each pause is below the idle limit, but the whole stream exceeds it.
    for (final part in ['one', 'two', 'three', 'four']) {
      client.body.add(client.delta({'content': part}));
      expect(
          await deltas.moveNext().timeout(const Duration(seconds: 2)), isTrue);
      expect(deltas.current, part);
      expect(trace['llm.first_chunk']?['firstChunkMs'], isA<int>());
      expect(trace, isNot(contains('llm.request.done')));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    client.usage();
    client.done();
    final result = await decision.timeout(const Duration(seconds: 2));
    await deltas.cancel();
    await preview.close();
    await client.body.close();
    expect(result?.assistantMessage, 'onetwothreefour');
    expect(result!.providerState, isNot(contains('_usage')));
    expect(trace['llm.request.done']?['inputTokens'], 15);
    expect(trace['llm.request.done']?['cacheReadInputTokens'], 9);
  });
}

void _runtimeTests() {
  // Only a deadlock guard. Each test controls the next network event.
  const guard = Duration(seconds: 2);
  late _ControlledClient client;
  late ProtocolStreamExecutionResult execution;
  late List<StreamingMessageEvent> events;
  late List<Object> errors;
  late Completer<void> text;
  late Completer<void> arguments;
  late Completer<void> ended;
  late Completer<void> abort;

  setUp(() async {
    client = _ControlledClient();
    events = [];
    errors = [];
    text = Completer<void>();
    arguments = Completer<void>();
    ended = Completer<void>();
    abort = Completer<void>();
    execution =
        await OpenAiChatCompletionsRuntime(httpClient: client).streamExecute(
      requestSpec: ChatCompletionsRequestSpec(
        request: oai.ChatCompletionCreateRequest.fromJson(const {
          'model': 'offline-model',
          'messages': [
            {'role': 'user', 'content': 'test'},
          ],
        }),
      ),
      runtimeConfig: _config,
      idleTimeout: const Duration(seconds: 30),
      overallTimeout: const Duration(minutes: 1),
      abortTrigger: abort.future,
    );
    final subscription = execution.events.listen((event) {
      events.add(event);
      if (event is! StreamingContentBlockDeltaEvent) return;
      if (event.deltaType == StreamingContentDeltaType.text &&
          !text.isCompleted) {
        text.complete();
      }
      if (event.deltaType == StreamingContentDeltaType.inputJson &&
          !arguments.isCompleted) {
        arguments.complete();
      }
    }, onError: errors.add, onDone: ended.complete);
    addTearDown(() async {
      await client.body.close();
      await subscription.cancel();
    });
  });

  test('shows split UTF-8 text before the next SSE frame or EOF', () async {
    final bytes = client.delta({'content': '消息📦'});
    final split = bytes.indexOf(0xf0) + 1;
    expect(split, greaterThan(0));
    client.body.add(bytes.sublist(0, split));
    client.body.add(bytes.sublist(split));
    await text.future.timeout(guard);
    expect(events.whereType<StreamingContentBlockDeltaEvent>().single.value,
        '消息📦');
    expect(events.whereType<StreamingMessageStopEvent>(), isEmpty);
    expect(ended.isCompleted, isFalse);
  });

  test('publishes partial tool JSON before more arguments arrive', () async {
    client.body.add(client.delta({
      'tool_calls': [
        {
          'index': 0,
          'id': 'query-1',
          'type': 'function',
          'function': {'name': 'web_search', 'arguments': '{"query":"'}
        }
      ],
    }));
    await arguments.future.timeout(guard);
    expect(events.whereType<StreamingContentBlockDeltaEvent>().single.value,
        '{"query":"');
    expect(events.whereType<StreamingMessageStopEvent>(), isEmpty);
    client.body.add(client.delta({
      'tool_calls': [
        {
          'index': 0,
          'function': {'arguments': '天气"}'}
        }
      ],
    }));
    client.done();
    await ended.future.timeout(guard);
    final accumulator = StreamingDecisionAccumulator();
    events.forEach(accumulator.consume);
    final call = accumulator.buildDecision()!.toolCalls.single;
    expect(call.providerCallId, 'query-1');
    expect(call.arguments, {'query': '天气'});
    expect(errors, isEmpty);
  });

  test('keeps literal [DONE] in content and stops on the marker before EOF',
      () async {
    client.body.add(client.delta({'content': '普通正文 [DONE] 后面还有内容'}));
    client.done();
    await ended.future.timeout(guard);
    expect(client.body.isClosed, isFalse);
    expect(events.whereType<StreamingContentBlockDeltaEvent>().single.value,
        '普通正文 [DONE] 后面还有内容');
    expect(events.whereType<StreamingMessageStopEvent>().single.messageId,
        'reply');
    expect(errors, isEmpty);
  });

  test('keeps a local preview ID out of provider state', () async {
    client.body
        .add(utf8.encode('data:{"choices":[{"delta":{"content":"ok"}}]}\n\n'));
    client.done();
    await ended.future.timeout(guard);
    final stop = events.whereType<StreamingMessageStopEvent>().single;
    expect(stop.messageId, events.first.messageId);
    expect(stop.providerMetadata, isNull);
    expect(errors, isEmpty);
  });

  test('delivers normalized usage from a trailing usage-only frame', () async {
    client.body.add(client.delta({'content': 'ok'}));
    client.usage();
    client.done();
    await client.body.close();
    await ended.future.timeout(guard);
    final metadata =
        events.whereType<StreamingMessageStopEvent>().single.providerMetadata!;
    expect(metadata, {'response_id': 'reply'});
    expect(execution.cacheUsage?.inputTokens, 15);
    expect(execution.cacheUsage?.outputTokens, 4);
    expect(execution.cacheUsage?.cacheReadInputTokens, 9);
    expect(errors, isEmpty);
  });

  for (final cancelled in [false, true]) {
    test(
        'partial stream cannot claim completion after ${cancelled ? 'abort' : 'error'}',
        () async {
      client.body.add(client.delta({'content': 'partial'}));
      await text.future.timeout(guard);
      if (cancelled) {
        abort.complete();
      } else {
        client.body.addError(StateError('connection lost'));
      }
      await ended.future.timeout(guard);
      expect(errors.single,
          cancelled ? isA<http.RequestAbortedException>() : isA<StateError>());
      expect(events.whereType<StreamingMessageStopEvent>(), isEmpty);
    });
  }
}

class _ControlledClient extends http.BaseClient {
  final body = StreamController<List<int>>();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request is http.AbortableRequest) {
      unawaited(request.abortTrigger?.then((_) {
        if (!body.isClosed) {
          body.addError(http.RequestAbortedException(request.url));
        }
      }));
    }
    return http.StreamedResponse(body.stream, 200,
        headers: {'content-type': 'text/event-stream'});
  }

  List<int> delta(Map<String, dynamic> data) {
    final frame = jsonEncode({
      'id': 'reply',
      'choices': [
        {'index': 0, 'delta': data}
      ]
    });
    return utf8.encode('data: $frame\n\n');
  }

  void done() => body.add(utf8.encode('data: [DONE]\n\n'));

  void usage() => body.add(utf8.encode(
      'data: {"id":"reply","choices":[],"usage":'
      '{"prompt_tokens":15,"completion_tokens":4,"prompt_cache_hit_tokens":9}}\n\n'));
}
