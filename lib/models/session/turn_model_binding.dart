import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../llm/api_protocol_resolver.dart';
import '../llm/llm_config.dart';

/// The selected model and endpoint identity retained by a suspended turn.
/// The turn ledger never stores API credentials or the raw endpoint URL.
class TurnModelBinding {
  static const key = 'turn_model_binding';

  const TurnModelBinding({
    required this.providerId,
    required this.modelId,
    required this.style,
    required this.endpoint,
    this.reasoningEffort,
  });

  /// Local provider catalog identity.
  final String providerId;

  /// Model identifier within that provider.
  final String modelId;

  /// Protocol used to build the original transcript.
  final ApiStyle style;

  /// Fingerprint of the selected service address.
  final String endpoint;

  /// Resolved effort for the primary planner.
  final String? reasoningEffort;

  static TurnModelBinding? capture(LLMConfig? config, {bool primary = false}) {
    final provider = config?.additionalConfig['llm.selected_provider_id'];
    final style = config?.apiStyle;
    if (config == null || provider is! String || style == null) return null;
    return TurnModelBinding(
      providerId: provider,
      modelId: config.model,
      style: style,
      endpoint: _fingerprint(config.apiUrl),
      reasoningEffort: primary
          ? config.sessionReasoningEffort ??
              config.modelSettings?.reasoningEffort ??
              'auto'
          : null,
    );
  }

  static TurnModelBinding? fromJson(Object? json) {
    if (json is! Map ||
        json['providerId'] is! String ||
        json['modelId'] is! String ||
        json['endpoint'] is! String) {
      return null;
    }
    final style = ApiStyle.values
        .where((style) => style.name == json['style'])
        .firstOrNull;
    if (style == null) return null;
    return TurnModelBinding(
      providerId: json['providerId'] as String,
      modelId: json['modelId'] as String,
      style: style,
      endpoint: json['endpoint'] as String,
      reasoningEffort: switch (json['reasoningEffort']) {
        final String value => value,
        _ => null,
      },
    );
  }

  Map<String, Object?> toJson() => {
        'providerId': providerId,
        'modelId': modelId,
        'style': style.name,
        'endpoint': endpoint,
        if (reasoningEffort != null) 'reasoningEffort': reasoningEffort,
      };

  bool matches(LLMConfig config) =>
      providerId == config.additionalConfig['llm.selected_provider_id'] &&
      modelId == config.model &&
      style == config.apiStyle &&
      endpoint == _fingerprint(config.apiUrl);

  static String _fingerprint(String url) =>
      sha256.convert(utf8.encode(url.trim())).toString();
}

/// A pending decision can be retried after the original model is restored.
class PendingTurnModelUnavailable implements Exception {
  const PendingTurnModelUnavailable(this.message);

  final String message;

  @override
  String toString() => message;
}
