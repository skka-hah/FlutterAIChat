import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'api_protocol_resolver.dart';

/// Compares completed planner requests within a single conversation and route.
/// Only bounded in-memory digests are retained. Logs receive counts and enums.
class PlannerCachePrefixTracker {
  static const _maxComparisons = 24;
  static const _maxContextItems = 256;

  final _previous = <_Route, PlannerCachePrefixSample>{};

  /// Capture the model-visible sections of the provider request before sending.
  PlannerCachePrefixSample capture({
    required int groupId,
    required int? turnId,
    required ApiStyle apiStyle,
    required String model,
    required String endpoint,
    required String? providerId,
    required Map<String, dynamic> payload,
  }) {
    final route = (
      groupId: groupId,
      apiStyle: apiStyle,
      model: model,
      provider: _digest([endpoint, providerId]),
    );
    final input = switch (apiStyle) {
      ApiStyle.responses => payload['input'],
      _ => payload['messages'],
    };
    final items = input is List ? input : <Object?>[];
    var systemCount = 0;
    if (apiStyle == ApiStyle.chatCompletions) {
      while (systemCount < items.length && _isInstruction(items[systemCount])) {
        systemCount++;
      }
    }
    final system = switch (apiStyle) {
      ApiStyle.responses => payload['instructions'],
      ApiStyle.anthropicMessages => _withoutCacheMarker(payload['system']),
      ApiStyle.chatCompletions => items.take(systemCount).toList(),
    };
    return PlannerCachePrefixSample._(
      route: route,
      turnId: turnId,
      tools: _digest([
        payload['tools'],
        payload['tool_choice'],
        payload['parallel_tool_calls'],
      ]),
      system: _digest(system),
      context: items
          .skip(systemCount)
          .take(_maxContextItems)
          .map((item) => _digest(apiStyle == ApiStyle.anthropicMessages
              ? _withoutCacheMarker(item)
              : item))
          .toList(growable: false),
      contextItemCount: items.length - systemCount,
    );
  }

  /// Compare to the preceding completed request, then keep this sample.
  Map<String, Object> complete(PlannerCachePrefixSample sample) {
    final previous = _previous.remove(sample._route);
    _previous[sample._route] = sample;
    if (_previous.length > _maxComparisons) {
      _previous.remove(_previous.keys.first);
    }
    if (previous == null) return {'prefixChange': 'firstSample'};

    var shared = 0;
    while (shared < previous._context.length &&
        shared < sample._context.length &&
        previous._context[shared] == sample._context[shared]) {
      shared++;
    }
    final change = switch (sample) {
      _ when previous._tools != sample._tools => 'tools',
      _ when previous._system != sample._system => 'system',
      _
          when shared == previous._contextItemCount &&
              shared == sample._contextItemCount =>
        'same',
      _ when shared == previous._contextItemCount => 'appendOnly',
      _ when shared == _maxContextItems && sample._contextItemCount > shared =>
        'comparisonLimit',
      _ => 'context',
    };
    return {
      'prefixChange': change,
      if (previous._turnId != null && sample._turnId != null)
        'prefixScope':
            previous._turnId == sample._turnId ? 'sameTurn' : 'nextTurn',
      'sharedContextItems': shared,
      'previousContextItems': previous._contextItemCount,
    };
  }

  static bool _isInstruction(Object? item) =>
      item is Map && (item['role'] == 'system' || item['role'] == 'developer');

  static Digest _digest(Object? value) =>
      sha256.convert(utf8.encode(jsonEncode(value)));

  // Cache markers can move while the model-visible text and block order match.
  static Object? _withoutCacheMarker(Object? item) {
    if (item is List) return item.map(_withoutCacheMarker).toList();
    if (item is! Map) return item;
    if (item.containsKey('cache_control')) {
      return {...item}..remove('cache_control');
    }
    if (item['content'] is List && item.containsKey('role')) {
      return {...item, 'content': _withoutCacheMarker(item['content'])};
    }
    return item;
  }
}

typedef _Route = ({
  int groupId,
  ApiStyle apiStyle,
  String model,
  Digest provider,
});

/// Digest snapshot of one admitted planner request, pending completion.
class PlannerCachePrefixSample {
  const PlannerCachePrefixSample._({
    required _Route route,
    required int? turnId,
    required Digest tools,
    required Digest system,
    required List<Digest> context,
    required int contextItemCount,
  })  : _route = route,
        _turnId = turnId,
        _tools = tools,
        _system = system,
        _context = context,
        _contextItemCount = contextItemCount;

  final _Route _route;
  final int? _turnId;
  final Digest _tools;
  final Digest _system;
  final List<Digest> _context;
  final int _contextItemCount;
}
