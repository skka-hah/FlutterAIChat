import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/repositories/llm_local_defaults.dart';

import 'headless_live_provider_matrix.dart';

class SelectedHeadlessLiveProvider {
  /// Concrete provider chosen for the current test run.
  final LlmProviderConfig provider;

  /// Human-readable reason emitted into test logs for visibility.
  final String selectionReason;

  const SelectedHeadlessLiveProvider({
    required this.provider,
    required this.selectionReason,
  });
}

/// Describes observed live-test behavior for one concrete upstream provider.
///
/// This stays in the test layer so provider-specific quirks do not leak into
/// production orchestration contracts.
enum StructuredCheckpointExpectation {
  /// The provider is expected to stably emit the structured checkpoint.
  required,

  /// The provider may emit the structured checkpoint, but real traffic has
  /// shown fallback to plain assistant text / inline completion is possible.
  opportunistic,
}

class HeadlessLiveProviderProfile {
  const HeadlessLiveProviderProfile({
    required this.askUserInteraction,
    required this.toolConfirmation,
    required this.multiToolContinuation,
  });

  /// Live expectation for the structured `ask_user_question` checkpoint.
  final StructuredCheckpointExpectation askUserInteraction;

  /// Live expectation for the shared write-confirmation checkpoint.
  final StructuredCheckpointExpectation toolConfirmation;

  /// Live expectation for whether the provider stably continues with multiple
  /// sequential tool decisions instead of collapsing to one tool or one final
  /// answer in the same scenario.
  final StructuredCheckpointExpectation multiToolContinuation;
}

/// A live suite runs only when its own protocol has an explicit provider ID.
bool isHeadlessLiveEnabled(
  ChatTurnProviderStyle style, {
  Map<String, String>? environment,
}) =>
    _styleOverrideKey(style, environment ?? Platform.environment) != null;

/// Read only the selected configuration. A bad override must not cause a
/// request using another account, even if the checkout has usable defaults.
LlmLocalDefaults loadInjectedLocalDefaults({
  Map<String, String>? environment,
  String defaultPath = 'config/local_defaults.json',
}) {
  final env = environment ?? Platform.environment;
  final path = (env['LIVE_LLM_LOCAL_DEFAULTS_PATH'] ??
          env['LOCAL_DEFAULTS_PATH'] ??
          defaultPath)
      .trim();
  if (path.isEmpty) {
    throw StateError('Empty headless live configuration path.');
  }
  try {
    final decoded = jsonDecode(File(path).readAsStringSync());
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException();
    }
    return LlmLocalDefaults.fromJson(decoded);
  } on FileSystemException {
    throw StateError(
      'Cannot read headless live configuration. Check LIVE_LLM_LOCAL_DEFAULTS_PATH.',
    );
  } on FormatException {
    // Parser errors can contain fragments of a private configuration.
    throw const FormatException('Invalid headless live configuration.');
  }
}

/// Resolve the requested account from the supplied provider list.
SelectedHeadlessLiveProvider selectHeadlessLiveProvider({
  required LlmLocalDefaults defaults,
  required ChatTurnProviderStyle style,
  Map<String, String>? environment,
  ApiProtocolResolver protocolResolver = const ApiProtocolResolver(),
}) {
  final resolvedEnvironment = environment ?? Platform.environment;
  final overrideId = _styleOverrideKey(style, resolvedEnvironment);
  final key = _styleEnvKey(style);
  if (overrideId == null) {
    throw StateError('Set $key to choose a headless live provider.');
  }
  final canonicalId = _normalizeProviderOverrideId(overrideId);
  final provider = defaults.providers
          .where((item) => item.id == overrideId)
          .firstOrNull ??
      defaults.providers.where((item) => item.id == canonicalId).firstOrNull;
  if (provider == null) {
    throw StateError(
        'Provider "$overrideId" from $key is missing in local defaults.');
  }
  final apiStyle =
      provider.apiStyle ?? protocolResolver.resolveStyle(provider.baseUrl);
  if (apiStyle.toChatTurnProviderStyle() != style) {
    throw StateError(
        'Provider "${provider.id}" does not match the protocol for $key.');
  }
  return SelectedHeadlessLiveProvider(
    provider: provider,
    selectionReason: provider.id == overrideId
        ? 'selected from $key override'
        : 'selected from $key override alias=$overrideId',
  );
}

String _normalizeProviderOverrideId(String providerId) {
  switch (providerId) {
    case 'minimax-openai':
      return 'minimax-openai-chat-completions';
    case 'deepseek-openai':
      return 'deepseek-openai-chat-completions';
    default:
      return providerId;
  }
}

HeadlessLiveProviderProfile resolveHeadlessLiveProviderProfile(
  String providerId,
) {
  return headlessLiveProviderMatrix[providerId] ??
      const HeadlessLiveProviderProfile(
        askUserInteraction: StructuredCheckpointExpectation.required,
        toolConfirmation: StructuredCheckpointExpectation.required,
        multiToolContinuation: StructuredCheckpointExpectation.required,
      );
}

String? _styleOverrideKey(
  ChatTurnProviderStyle style,
  Map<String, String> environment,
) {
  final key = _styleEnvKey(style);
  final value = environment[key]?.trim();
  return value == null || value.isEmpty ? null : value;
}

String _styleEnvKey(ChatTurnProviderStyle style) {
  switch (style) {
    case ChatTurnProviderStyle.openaiResponses:
      return 'HEADLESS_LIVE_PROVIDER_RESPONSES';
    case ChatTurnProviderStyle.openaiChatCompletions:
      return 'HEADLESS_LIVE_PROVIDER_CHAT_COMPLETIONS';
    case ChatTurnProviderStyle.anthropicMessages:
      return 'HEADLESS_LIVE_PROVIDER_ANTHROPIC';
    case ChatTurnProviderStyle.geminiGenerateContent:
      return 'HEADLESS_LIVE_PROVIDER_GEMINI';
  }
}
