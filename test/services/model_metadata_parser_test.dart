import 'package:ai_chat/services/model_metadata_parser.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('reads declared token limits and modalities from OpenRouter metadata',
      () {
    final metadata = ModelMetadataParser.parse({
      'context_length': 1050000,
      'architecture': {
        'input_modalities': ['file', 'image', 'text', 'audio'],
        'output_modalities': ['text'],
      },
      'top_provider': {'max_completion_tokens': 128000},
    });

    expect(metadata.contextWindowTotal, 1050000);
    expect(metadata.maxOutputTokens, 128000);
    expect(metadata.maxInputTokens, isNull);
    expect(
        metadata.features?.inputModalities, ['file', 'image', 'text', 'audio']);
    expect(metadata.features?.outputModalities, ['text']);
    expect(metadata.features?.image?.generation, isNull);
  });

  test('preserves explicit flat metadata when both shapes are present', () {
    final metadata = ModelMetadataParser.parse({
      'context_window': 100000,
      'context_length': 1050000,
      'max_input_tokens': 80000,
      'max_output_tokens': 20000,
      'input_modalities': ['text'],
      'output_modalities': ['text'],
      'architecture': {
        'input_modalities': ['file', 'image', 'text'],
        'output_modalities': ['text', 'audio'],
      },
      'top_provider': {'max_completion_tokens': 128000},
    });

    expect(metadata.contextWindowTotal, 100000);
    expect(metadata.maxInputTokens, 80000);
    expect(metadata.maxOutputTokens, 20000);
    expect(metadata.features?.inputModalities, ['text']);
    expect(metadata.features?.outputModalities, ['text']);
  });

  test('does not infer missing metadata from incomplete nested fields', () {
    final metadata = ModelMetadataParser.parse({
      'context_length': 1050000,
      'architecture': {'modality': 'text+image->text'},
      'top_provider': {'max_completion_tokens': null},
    });

    expect(metadata.contextWindowTotal, 1050000);
    expect(metadata.maxInputTokens, isNull);
    expect(metadata.maxOutputTokens, isNull);
    expect(metadata.features, isNull);
  });
}
