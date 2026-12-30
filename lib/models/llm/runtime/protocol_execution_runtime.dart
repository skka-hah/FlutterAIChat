import 'dart:async';

import '../llm_cache_usage.dart';
import '../llm_config.dart';
import '../streaming_message_event.dart';
import 'protocol_request_spec.dart';

/// Unified execution interface for provider protocol runtimes.
///
/// A runtime is responsible for transport execution only: it receives a
/// protocol-native request spec and returns normalized execution artifacts.
abstract class ProtocolExecutionRuntime {
  const ProtocolExecutionRuntime();

  Future<ProtocolExecutionResult> execute({
    required ProtocolRequestSpec requestSpec,
    required LLMConfig runtimeConfig,
    required Duration timeout,
  });

  /// [abortTrigger] stops just this HTTP request, including any pending
  /// headers and body reads, without closing a shared client.
  Future<ProtocolStreamExecutionResult> streamExecute({
    required ProtocolRequestSpec requestSpec,
    required LLMConfig runtimeConfig,
    required Duration idleTimeout,
    required Duration overallTimeout,
    Future<void>? abortTrigger,
  });
}

class ProtocolExecutionResult {
  const ProtocolExecutionResult({
    required this.rawResponseJson,
    this.cacheUsage,
  });

  /// Provider-shaped response JSON used by existing tool-loop parsers.
  final Map<String, dynamic> rawResponseJson;

  /// Optional normalized usage extracted from provider-native metadata.
  final LlmCacheUsage? cacheUsage;
}

/// Provider-reported stops that matter when validating a streamed decision.
enum ProtocolStreamTermination { outputLength }

class ProtocolStreamExecutionResult {
  ProtocolStreamExecutionResult({
    required this.events,
    this.nonStreamingFallbackJson,
    LlmCacheUsage? cacheUsage,
    LlmCacheUsage? Function()? readStreamUsage,
    ProtocolStreamTermination? Function()? readStreamTermination,
  })  : _initialUsage = cacheUsage,
        _readStreamUsage = readStreamUsage,
        _readStreamTermination = readStreamTermination;

  /// Unified preview events consumed by accumulator and preview projector.
  final Stream<StreamingMessageEvent> events;

  /// Some providers may answer a streaming request with a single JSON body.
  final Map<String, dynamic>? nonStreamingFallbackJson;

  final LlmCacheUsage? _initialUsage;
  final LlmCacheUsage? Function()? _readStreamUsage;
  final ProtocolStreamTermination? Function()? _readStreamTermination;

  /// Read after consuming [events]. Some providers report usage only in a
  /// trailing data frame, after the last text or tool delta.
  LlmCacheUsage? get cacheUsage => _readStreamUsage?.call() ?? _initialUsage;

  /// Read after consuming [events]. This diagnostic is not replay state.
  ProtocolStreamTermination? get termination => _readStreamTermination?.call();
}
