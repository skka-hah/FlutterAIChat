@Tags(['unit'])
library;

import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/services/model_capability_sources/catalog_model_capability_source.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../testing/testing.dart';

void main() {
  test('maps models.dev catalog entry into resolved capability', () async {
    final source = CatalogModelCapabilitySource(
      httpClient: FakeHttpClient()
        ..enqueueJson({
          'models': {
            'openai/gpt-5': {
              'id': 'openai/gpt-5',
              'limit': {
                'context': 1000000,
                'output': 32000,
              },
            },
          },
        }),
    );

    final capability = await source.fetch(
      const LLMConfig(
        apiKey: 'k',
        apiUrl: 'https://api.openai.com/v1',
        model: 'gpt-5',
        apiStyle: ApiStyle.responses,
        additionalConfig: {
          'llm.selected_provider_id': 'openai',
          'llm.selected_base_url': 'https://api.openai.com/v1',
          'llm.selected_api_style': 'responses',
        },
      ),
    );

    expect(capability?.contextWindowTotal, 1000000);
    expect(capability?.maxOutputTokens, 32000);
    expect(capability?.modelId, 'gpt-5');
  });
}
