import 'dart:convert';
import 'dart:io';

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
    test(
      'planner cache probe across sequential Read calls for $apiStyle',
      () => _probePlannerCache(
        style: style,
        apiStyle: apiStyle,
        sequentialReads: true,
      ),
      tags: const ['live-headless-agent'],
      skip: !isHeadlessLiveEnabled(style),
    );
  }

  const chatCompletions = ChatTurnProviderStyle.openaiChatCompletions;
  final runPrefixComparison = isHeadlessLiveEnabled(chatCompletions) &&
      Platform.environment['RUN_LIVE_PLANNER_CACHE_PREFIX_AB'] == '1';
  final comparisonNonce = DateTime.now().microsecondsSinceEpoch.toString();
  for (final (group, layout) in const [
    (1, _ClockLayout.clockAtTail),
    (1, _ClockLayout.retainedClock),
    (1, _ClockLayout.preserveInitialClock),
    (2, _ClockLayout.preserveInitialClock),
    (2, _ClockLayout.retainedClock),
    (2, _ClockLayout.clockAtTail),
  ]) {
    test(
      'DeepSeek native planner cache prefix A/B ${layout.name} sample $group',
      () => _probePlannerCache(
        style: chatCompletions,
        apiStyle: 'chatCompletions',
        comparisonLayout: layout,
        comparisonSample: group,
        comparisonNonce: comparisonNonce,
      ),
      tags: const ['live-headless-agent'],
      skip: !runPrefixComparison,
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
  _ClockLayout? comparisonLayout,
  int? comparisonSample,
  String? comparisonNonce,
  bool sequentialReads = false,
}) async {
  final client = _PlannerProbeClient(
    clockLayout: comparisonLayout,
    syntheticCacheScope: comparisonLayout == null
        ? null
        : 'planner_cache_${comparisonNonce}_${comparisonSample}_${comparisonLayout.name}',
  );
  addTearDown(client.close);
  final harness = await ChatSendLiveTestHarness.bootstrap(
    providerStyle: style,
    httpClient: client,
  );
  addTearDown(harness.dispose);

  const receiptPath = 'docs/receipt.md';
  const indexPath = 'docs/current.md';
  const receiptId = 'BATCH-Q9K2-N';
  const warehouse = 'NORTH-67';
  await harness.prepareWorkspaceFixture(
    scenarioId: 'planner_cache',
    files: {
      if (sequentialReads) indexPath: 'Receipt file: $receiptPath\n',
      receiptPath: 'Receipt: $receiptId\nWarehouse: $warehouse\n',
    },
  );
  final probeHeader =
      'Synthetic cache probe ${comparisonNonce ?? DateTime.now().microsecondsSinceEpoch}';
  // Dense synthetic data gives the provider enough tokens to cache while
  // keeping the fixture below the app's conservative context estimate.
  final context = List.generate(
    120,
    (index) => '0/71/$index/${index * 23 + 333}/23/156/915',
  ).join('\n');
  final readInstruction = sequentialReads
      ? 'Read $indexPath, then read only the receipt file it points to. '
          'Tell me the receipt identifier exactly.'
      : 'Read $receiptPath from the current workspace and tell me the receipt '
          'identifier exactly.';
  await harness.sendUserMessage(
    '$probeHeader\n\n'
    'Background calibration notes below are synthetic.\n\n$context\n'
    '$readInstruction I only need the identifier in the answer.',
  );
  final firstTurn = await harness.snapshotState();
  expectNoPlannerRequestFailure(firstTurn);
  expectTurnState(firstTurn, expectedStatus: ChatTurnStatus.completed);
  final readEvents = firstTurn.events.where((event) =>
      event.eventType == ChatEventType.toolResult &&
      event.payloadJson?['toolName'] == 'Read');
  expect(readEvents.length, greaterThanOrEqualTo(sequentialReads ? 2 : 1));
  if (sequentialReads) {
    expect(
      [
        for (final event in readEvents)
          if (event.payloadJson?['data'] case {'filePath': final String path})
            path,
      ],
      containsAllInOrder([endsWith(indexPath), endsWith(receiptPath)]),
    );
  }
  expect(_finalAnswer(firstTurn), contains(receiptId));

  List<Map<String, dynamic>> plannerUsage() => harness
      .llmRequestDoneEvents(label: 'native_planner', apiStyle: apiStyle)
      .map((entry) => entry['data'] as Map<String, dynamic>)
      .toList(growable: false);

  final firstTurnRequestCount = plannerUsage().length;
  expect(firstTurnRequestCount, greaterThanOrEqualTo(sequentialReads ? 3 : 2));
  expect(client.requests, hasLength(firstTurnRequestCount));
  if (comparisonLayout != null &&
      comparisonLayout != _ClockLayout.clockAtTail) {
    final initial = client.requests.first;
    for (final replay in client.requests.skip(1)) {
      expect(_sharedPrefix(initial, replay).length, initial.length,
          reason: 'The control should preserve the complete initial prefix.');
    }
  }

  client.followUpStarted = true;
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
  if (comparisonLayout == _ClockLayout.retainedClock) {
    final initial = client.requests.first;
    for (final replay in client.requests.skip(firstTurnRequestCount)) {
      expect(_sharedPrefix(initial, replay).length, initial.length,
          reason: 'Retaining the anchor must preserve the first-turn prefix.');
    }
  }
  for (var i = 0; i < usage.length; i += 1) {
    final previous = i == 0 ? const <String>[] : client.requests[i - 1];
    final prefix = _sharedPrefix(previous, client.requests[i]);
    final initialPrefix =
        _sharedPrefix(client.requests.first, client.requests[i]);
    final phase = switch (i) {
      0 => 'initial',
      _ when i < firstTurnRequestCount => 'tool_replay',
      _ => 'follow_up',
    };
    final stats = usage[i];
    final input = stats['totalInputTokens'] as int?;
    final previousInput =
        i == 0 ? null : usage[i - 1]['totalInputTokens'] as int?;
    final inputDelta =
        input != null && previousInput != null ? input - previousInput : null;
    debugPrintSynchronously(
      'Planner cache probe apiStyle=$apiStyle phase=$phase '
      'layout=${comparisonLayout?.name ?? 'production'} '
      'sample=${comparisonSample ?? '-'} '
      'request=${i + 1} sharedSections=${prefix.length} '
      'previousSections=${previous.length} '
      'firstDifference=${_sectionAt(previous, prefix.length)}:'
      '${_sectionAt(client.requests[i], prefix.length)} '
      'sharedJsonBytes=${utf8.encode(prefix.join()).length} '
      'initialPrefixSections=${initialPrefix.length}/${client.requests.first.length} '
      'inputDelta=$inputDelta '
      'inputTokens=${stats['inputTokens']} '
      'totalInputTokens=$input '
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
  if (comparisonLayout != null) {
    var laterInput = 0;
    var laterRead = 0;
    for (final stats in usage.skip(1)) {
      laterInput += stats['totalInputTokens'] as int;
      laterRead +=
          (stats['cacheReadInputTokens'] ?? stats['cachedInputTokens']) as int;
    }
    debugPrintSynchronously(
      'Planner cache probe comparison layout=${comparisonLayout.name} '
      'sample=$comparisonSample postInitialInput=$laterInput '
      'postInitialRead=$laterRead postInitialMiss=${laterInput - laterRead}',
    );
  }
}

enum _ClockLayout { clockAtTail, preserveInitialClock, retainedClock }

String _sectionAt(List<String> sections, int index) {
  if (index >= sections.length) return 'end';
  final section = jsonDecode(sections[index]);
  if (_isClockReminder(section)) return 'clock';
  if (_isClockSample(section)) return 'clock_sample';
  if (section is! Map) return 'other';
  return switch (section['role']) {
    'user' => 'user',
    'assistant' => 'assistant',
    'tool' => 'tool',
    'system' => 'system',
    _ => switch (section['type']) {
        'function_call' => 'function_call',
        'function_call_output' => 'function_call_output',
        _ => 'other',
      },
  };
}

const _systemReminder = '<system-reminder>\n';
const _clockHeading = '# currentDate\n';
const _clockSampleHeading = '# planningClockSample\n';

bool _isClockReminder(Object? message) =>
    _userText(message)?.startsWith('$_systemReminder$_clockHeading') ?? false;

bool _isClockSample(Object? message) =>
    _userText(message)?.startsWith('$_systemReminder$_clockSampleHeading') ??
    false;

String? _userText(Object? message) {
  if (message is! Map || message['role'] != 'user') return null;
  final content = message['content'];
  final text = switch (content) {
    final String value => value,
    [final Map block] => block['text'],
    _ => null,
  };
  return text is String ? text : null;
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
  _PlannerProbeClient({this.clockLayout, this.syntheticCacheScope});

  final _delegate = http.Client();
  final _ClockLayout? clockLayout;
  final String? syntheticCacheScope;
  final requests = <List<String>>[];
  bool followUpStarted = false;
  (int, Object?)? _initialClock;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    Map<String, dynamic>? payload;
    if (request is http.Request && request.body.isNotEmpty) {
      payload = jsonDecode(request.body) as Map<String, dynamic>;
      if (payload['stream'] == true && clockLayout != null) {
        expect(payload['model'], 'deepseek-v4-pro',
            reason: 'The controlled comparison must use the same model.');
        expect(request.url.host, 'api.deepseek.com',
            reason: 'The controlled comparison must use the same endpoint.');
        // Use the provider's documented per-user cache isolation so the
        // comparison lanes can send the same prompt before measuring replay.
        payload['user_id'] = syntheticCacheScope;
        final messages = payload['messages'] as List;
        _restoreTailClockForComparison(messages);
        if (clockLayout == _ClockLayout.retainedClock ||
            (clockLayout == _ClockLayout.preserveInitialClock &&
                !followUpStarted)) {
          _anchorInitialClock(
            messages,
            keepFreshClock: clockLayout == _ClockLayout.retainedClock,
          );
        }
        request.body = jsonEncode(payload);
      }
    }
    final response = await _delegate.send(request);
    if (response.statusCode >= 400) {
      debugPrintSynchronously(
        'Planner cache probe transport HTTP ${response.statusCode}',
      );
      return response;
    }
    if (payload != null && payload['stream'] == true) {
      final items = (payload['input'] ?? payload['messages']) as List;
      requests.add([
        for (final key in ['tools', 'tool_choice', 'system', 'instructions'])
          if (payload.containsKey(key)) jsonEncode(payload[key]),
        ...items.map(jsonEncode),
      ]);
    }
    return response;
  }

  // Rebuild the original tail-only layout before applying the experiment. The
  // unmodified planner probe above still observes the app's actual wire layout.
  void _restoreTailClockForComparison(List<dynamic> messages) {
    String? latestSample;
    messages.removeWhere((message) {
      if (!_isClockSample(message)) return false;
      latestSample = _userText(message);
      return true;
    });
    if (latestSample != null && !messages.any(_isClockReminder)) {
      messages.add({
        'role': 'user',
        'content':
            latestSample!.replaceFirst(_clockSampleHeading, _clockHeading),
      });
    }
  }

  // Rewrite only synthetic clock hints. The real Harness builds and executes
  // the same native tool calls and replays the same tool results in each lane.
  void _anchorInitialClock(
    List<dynamic> messages, {
    required bool keepFreshClock,
  }) {
    final clockIndexes = [
      for (var i = 0; i < messages.length; i += 1)
        if (_isClockReminder(messages[i])) i,
    ];
    expect(clockIndexes, hasLength(1),
        reason: 'The synthetic task has one current clock and no memory.');
    final clockIndex = clockIndexes.single;
    final initialClock = _initialClock;
    if (initialClock == null) {
      _initialClock = (clockIndex, messages[clockIndex]);
      return;
    }
    if (!keepFreshClock) messages.removeAt(clockIndex);
    messages.insert(initialClock.$1, initialClock.$2);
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
