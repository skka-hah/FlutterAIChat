import 'dart:convert';

import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import '../../test_utils/local_test_provider_selector.dart';
import 'chat_send_live_assertions.dart';
import 'chat_send_live_test_harness.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();

  for (final (style, apiStyle) in const [
    (ChatTurnProviderStyle.openaiChatCompletions, 'chatCompletions'),
    (ChatTurnProviderStyle.anthropicMessages, 'anthropicMessages'),
    (ChatTurnProviderStyle.openaiResponses, 'responses'),
  ]) {
    test(
      'planner cache probe for $apiStyle across tool replay and a follow-up',
      () => _probePlannerCache(style: style, apiStyle: apiStyle),
      tags: const ['live-headless-agent'],
      skip: !isHeadlessLiveEnabled(style),
    );
  }

  test(
    'responses exact repeat shows cache-hit evidence in recent logs',
    () async {
      final harness = await ChatSendLiveTestHarness.bootstrap(
        providerStyle: ChatTurnProviderStyle.openaiResponses,
      );
      await harness.clearLogFile();
      harness.clearLlmTraceEntries();

      final prompt = _buildLongStablePrompt(
        tail: 'Case=exact_repeat. Reply with EXACT_REPEAT_OK only.',
      );
      final messages = _summaryMessages(prompt);
      await harness.summarizeMessages(messages);
      await harness.summarizeMessages(messages);

      final stats = await _waitForPositiveCacheField(
        harness,
        fieldName: 'cachedInputTokens',
        apiStyle: 'responses',
      );
      expect(_hasPositiveCacheField(stats, 'cachedInputTokens'), isTrue);
      await harness.dispose();
    },
    tags: const ['live-headless-agent'],
    skip: !isHeadlessLiveEnabled(ChatTurnProviderStyle.openaiResponses),
  );

  test(
    'chat completions stable prefix with dynamic tail shows cache-hit evidence in recent logs',
    () async {
      final harness = await ChatSendLiveTestHarness.bootstrap(
        providerStyle: ChatTurnProviderStyle.openaiChatCompletions,
      );
      await harness.clearLogFile();
      harness.clearLlmTraceEntries();

      final prefix = _buildLongStablePrefix();
      await harness.summarizeMessages(
        _summaryMessages(
          '$prefix\n\nCase=stable_prefix_dynamic_tail\nTail=A\nReply with PREFIX_TAIL_A only.',
        ),
      );
      await harness.summarizeMessages(
        _summaryMessages(
          '$prefix\n\nCase=stable_prefix_dynamic_tail\nTail=B\nReply with PREFIX_TAIL_B only.',
        ),
      );

      final stats = await _waitForPositiveCacheField(
        harness,
        fieldName: 'cachedInputTokens',
        apiStyle: 'chatCompletions',
      );
      expect(_hasPositiveCacheField(stats, 'cachedInputTokens'), isTrue);
      await harness.dispose();
    },
    tags: const ['live-headless-agent'],
    skip: !isHeadlessLiveEnabled(ChatTurnProviderStyle.openaiChatCompletions),
  );

  test(
    'anthropic exact repeat shows cache-read evidence in recent logs',
    () async {
      final harness = await ChatSendLiveTestHarness.bootstrap(
        providerStyle: ChatTurnProviderStyle.anthropicMessages,
      );
      await harness.clearLogFile();
      harness.clearLlmTraceEntries();

      final prompt = _buildLongStablePrompt(
        tail:
            'Case=anthropic_exact_repeat. Reply with ANTHROPIC_REPEAT_OK only.',
      );
      final messages = _summaryMessages(prompt);
      await harness.summarizeMessages(messages);
      await harness.summarizeMessages(messages);

      final stats = await _waitForPositiveCacheField(
        harness,
        fieldName: 'cacheReadInputTokens',
        apiStyle: 'anthropicMessages',
      );
      expect(_hasPositiveCacheField(stats, 'cacheReadInputTokens'), isTrue);
      await harness.dispose();
    },
    tags: const ['live-headless-agent'],
    skip: !isHeadlessLiveEnabled(ChatTurnProviderStyle.anthropicMessages),
  );
}

Future<void> _probePlannerCache({
  required ChatTurnProviderStyle style,
  required String apiStyle,
}) async {
  final client = _PlannerProbeClient();
  addTearDown(client.close);
  final harness = await ChatSendLiveTestHarness.bootstrap(
    providerStyle: style,
    httpClient: client,
  );
  addTearDown(harness.dispose);

  const receiptPath = 'docs/receipt.md';
  const receiptId = 'BATCH-Q9K2-N';
  const warehouse = 'NORTH-67';
  await harness.prepareWorkspaceFixture(
    scenarioId: 'planner_cache',
    files: {receiptPath: 'Receipt: $receiptId\nWarehouse: $warehouse\n'},
  );
  final probeHeader =
      'Synthetic cache probe ${DateTime.now().microsecondsSinceEpoch}';
  // Dense synthetic data gives the provider enough tokens to cache while
  // keeping the fixture below the app's conservative context estimate.
  final context = List.generate(
    120,
    (index) => '0/71/$index/${index * 23 + 333}/23/156/915',
  ).join('\n');
  await harness.sendUserMessage(
    '$probeHeader\n\n'
    'Background calibration notes below are synthetic.\n\n$context\n'
    'Read $receiptPath from the current workspace and tell me the receipt '
    'identifier exactly. I only need the identifier in the answer.',
  );
  final firstTurn = await harness.snapshotState();
  expectNoPlannerRequestFailure(firstTurn);
  expectTurnState(firstTurn, expectedStatus: ChatTurnStatus.completed);
  expect(
    firstTurn.events.any(
      (event) =>
          event.eventType == ChatEventType.toolResult &&
          event.payloadJson?['toolName'] == 'Read',
    ),
    isTrue,
  );
  expect(_finalAnswer(firstTurn), contains(receiptId));

  List<Map<String, dynamic>> plannerUsage() => harness
      .llmRequestDoneEvents(label: 'native_planner', apiStyle: apiStyle)
      .map((entry) => entry['data'] as Map<String, dynamic>)
      .toList(growable: false);

  final firstTurnRequestCount = plannerUsage().length;
  expect(firstTurnRequestCount, greaterThanOrEqualTo(2));
  expect(client.requests, hasLength(firstTurnRequestCount));

  await harness.sendUserMessage(
    'What was the warehouse in the receipt you just read? Give its exact '
    'value using the existing read result.',
  );
  final followUp = await harness.snapshotState();
  expectNoPlannerRequestFailure(followUp);
  expectTurnState(followUp, expectedStatus: ChatTurnStatus.completed);
  expect(_finalAnswer(followUp), contains(warehouse));

  final usage = plannerUsage();
  expect(
    harness.llmRequestDoneEvents(label: 'side_summary'),
    isEmpty,
    reason: 'The cache probe requires uncompressed prompt replay.',
  );
  expect(usage, hasLength(client.requests.length));
  expect(usage.length, greaterThan(firstTurnRequestCount));
  for (var i = 0; i < usage.length; i += 1) {
    final previous = i == 0 ? const <String>[] : client.requests[i - 1];
    final prefix = _sharedPrefix(previous, client.requests[i]);
    final phase = switch (i) {
      0 => 'initial',
      _ when i < firstTurnRequestCount => 'tool_replay',
      _ => 'follow_up',
    };
    final stats = usage[i];
    debugPrintSynchronously(
      'Planner cache probe apiStyle=$apiStyle phase=$phase '
      'request=${i + 1} sharedSections=${prefix.length} '
      'sharedJsonBytes=${utf8.encode(prefix.join()).length} '
      'inputTokens=${stats['inputTokens']} '
      'totalInputTokens=${stats['totalInputTokens']} '
      'outputTokens=${stats['outputTokens']} '
      'cachedInputTokens=${stats['cachedInputTokens']} '
      'cacheReadInputTokens=${stats['cacheReadInputTokens']} '
      'cacheWriteInputTokens=${stats['cacheWriteInputTokens']} '
      'cacheMissInputTokens=${stats['cacheMissInputTokens']}',
    );
  }
  for (final (previous, current, phase) in [
    (0, 1, 'first tool call'),
    (firstTurnRequestCount - 1, firstTurnRequestCount, 'follow-up'),
  ]) {
    expect(
      _sharedPrefix(client.requests[previous], client.requests[current])
          .any((section) => section.contains(probeHeader)),
      isTrue,
      reason: 'The original request must remain in the common prefix '
          'for the $phase.',
    );
  }
  for (final stats in usage) {
    expect(stats['totalInputTokens'], isNonNegative);
    expect(
      stats['cacheReadInputTokens'] ?? stats['cachedInputTokens'],
      isNonNegative,
      reason: '$apiStyle must report the cache count for each planner request. '
          'A reported zero is valid.',
    );
  }
}

String? _finalAnswer(ChatSendLiveStateSnapshot state) => state.events
    .lastWhere((event) => event.eventType == ChatEventType.finalAnswer)
    .content;

List<String> _sharedPrefix(List<String> left, List<String> right) {
  final prefix = <String>[];
  for (var i = 0; i < left.length && i < right.length; i += 1) {
    if (left[i] != right[i]) break;
    prefix.add(left[i]);
  }
  return prefix;
}

/// Compares serialized prompt sections in this synthetic fixture. This exposes
/// application changes without claiming to measure provider-side tokenization.
class _PlannerProbeClient extends http.BaseClient {
  final _delegate = http.Client();
  final requests = <List<String>>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final response = await _delegate.send(request);
    if (response.statusCode >= 400) {
      debugPrintSynchronously(
        'Planner cache probe transport HTTP ${response.statusCode}',
      );
      return response;
    }
    if (request is http.Request) {
      final payload = jsonDecode(request.body) as Map<String, dynamic>;
      if (payload['stream'] == true) {
        final items = (payload['input'] ?? payload['messages']) as List;
        requests.add([
          for (final key in ['tools', 'tool_choice', 'system', 'instructions'])
            if (payload.containsKey(key)) jsonEncode(payload[key]),
          ...items.map(jsonEncode),
        ]);
      }
    }
    return response;
  }

  @override
  void close() => _delegate.close();
}

String _buildLongStablePrompt({required String tail}) {
  return '${_buildLongStablePrefix()}\n\n$tail';
}

List<ChatMessage> _summaryMessages(String prompt) {
  return [
    ChatMessage(
      text: prompt,
      role: MessageRole.user,
    ),
  ];
}

String _buildLongStablePrefix() {
  final buffer = StringBuffer();
  for (var i = 0; i < 120; i += 1) {
    buffer.writeln(
      'Stable cache prefix segment $i: This is a repeated probe sentence for cache observation only.',
    );
  }
  return buffer.toString();
}

Future<List<Map<String, int?>>> _waitForPositiveCacheField(
  ChatSendLiveTestHarness harness, {
  required String fieldName,
  required String apiStyle,
}) async {
  for (var i = 0; i < 120; i += 1) {
    final traceValues = _traceCacheFields(
      harness.llmRequestDoneEvents(
        label: 'side_summary',
        apiStyle: apiStyle,
      ),
    );
    if (_hasPositiveCacheField(traceValues, fieldName)) {
      return traceValues;
    }
    final stats = await harness.readRecentCacheStats();
    final values = _recentCacheFields(stats);
    if (_hasPositiveCacheField(values, fieldName)) {
      return values;
    }
    final logText = await harness.readLogFileText();
    if (_hasPositiveCacheFieldInLog(logText, fieldName)) {
      return <Map<String, int?>>[
        <String, int?>{
          'cachedInputTokens': _readPositiveFieldFromLog(
            logText,
            'cachedInputTokens',
          ),
          'cacheReadInputTokens': _readPositiveFieldFromLog(
            logText,
            'cacheReadInputTokens',
          ),
        },
      ];
    }
    await Future<void>.delayed(const Duration(milliseconds: 500));
  }
  final traceValues = _traceCacheFields(
    harness.llmRequestDoneEvents(
      label: 'side_summary',
      apiStyle: apiStyle,
    ),
  );
  if (traceValues.isNotEmpty) {
    return traceValues;
  }
  final stats = await harness.readRecentCacheStats();
  return _recentCacheFields(stats);
}

List<Map<String, int?>> _recentCacheFields(dynamic stats) {
  final recentRequests = stats.recentRequests as List<dynamic>;
  return recentRequests
      .map(
        (request) => <String, int?>{
          'cachedInputTokens': request.cachedInputTokens as int?,
          'cacheReadInputTokens': request.cacheReadInputTokens as int?,
        },
      )
      .toList(growable: false);
}

List<Map<String, int?>> _traceCacheFields(List<Map<String, dynamic>> events) {
  return events.map((entry) {
    final data = entry['data'] as Map<String, dynamic>;
    return <String, int?>{
      'cachedInputTokens': data['cachedInputTokens'] as int?,
      'cacheReadInputTokens': data['cacheReadInputTokens'] as int?,
    };
  }).toList(growable: false);
}

bool _hasPositiveCacheField(
  List<Map<String, int?>> values,
  String fieldName,
) {
  for (final item in values) {
    final value = item[fieldName];
    if (value != null && value > 0) {
      return true;
    }
  }
  return false;
}

bool _hasPositiveCacheFieldInLog(String logText, String fieldName) {
  return (_readPositiveFieldFromLog(logText, fieldName) ?? 0) > 0;
}

int? _readPositiveFieldFromLog(String logText, String fieldName) {
  final escapedFieldName = RegExp.escape(fieldName);
  final matches = RegExp('$escapedFieldName=(\\d+)').allMatches(logText);
  for (final match in matches) {
    final value = int.tryParse(match.group(1) ?? '');
    if (value != null && value > 0) {
      return value;
    }
  }
  return null;
}
