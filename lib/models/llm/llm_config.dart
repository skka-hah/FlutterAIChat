import 'api_protocol_resolver.dart';
import 'llm_provider_model.dart';

class LLMConfig {
  final String apiKey;
  final String apiUrl;
  final String model;
  final ApiStyle? apiStyle;
  final Map<String, dynamic> additionalConfig;
  final LlmProviderModel? modelSettings;

  /// Session override. `auto` explicitly requests the provider default.
  final String? sessionReasoningEffort;

  const LLMConfig({
    required this.apiKey,
    required this.apiUrl,
    required this.model,
    this.apiStyle,
    this.additionalConfig = const {},
    this.modelSettings,
    this.sessionReasoningEffort,
  });
}
