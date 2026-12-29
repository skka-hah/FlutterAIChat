import 'package:ai_chat/models/tool/tool_definition.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/handlers/submit_model_recommendation_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';

const _name = SubmitModelRecommendationToolHandler.toolName;
const _recommendation = {
  'modelId': 'catalog-model',
  'role': 'primary',
  'reason': 'The catalog declares tool calling.',
  'evidenceIds': <String>[],
};
const _observation = {
  'modelId': 'catalog-model',
  'field': 'image.generation',
  'value': false,
  'evidenceId': 'page-1',
};
const _submission = {
  'recommendations': [_recommendation],
  'observations': [_observation],
};

void main() {
  final now = DateTime(2026);
  const accepted = ToolResult(
    toolName: _name,
    status: ToolExecutionStatus.success,
    summary: 'Report received',
    data: {'recommendationCount': 1, 'observationCount': 1},
  );
  final received = <Map<String, dynamic>>[];
  final handler = SubmitModelRecommendationToolHandler(
    submit: (arguments) {
      received.add(arguments);
      return accepted;
    },
  );
  setUp(received.clear);

  test('definition declares a regular localized native tool with closed input',
      () {
    final definition = handler.definition;
    expect(definition.name, 'submit_model_recommendation');
    expect(definition.resolvedRuntimeKind, ToolRuntimeKind.immediate);
    expect(definition.isConcurrencySafe, isFalse);
    expect(
      definition.resolveDescriptionForModel(PromptLocale.chinese),
      contains('已读页面'),
    );
    final schema = definition.toPlannerJsonSchema();
    expect(schema['required'], ['recommendations', 'observations']);
    expect(schema['additionalProperties'], isFalse);
    final fields = schema['properties'] as Map<String, dynamic>;
    expect(fields.keys, unorderedEquals(['recommendations', 'observations']));
    final recommendation = fields['recommendations']['items'];
    expect(recommendation['additionalProperties'], isFalse);
    expect(recommendation['properties']['role']['enum'],
        ['primary', 'side', 'imageGeneration']);
    final observation = fields['observations']['items'];
    expect(observation['additionalProperties'], isFalse);
    expect(observation['properties']['value']['type'], 'boolean');
    expect(
      observation['properties']['field']['enum'],
      containsAll([
        'tools',
        'inputModalities.image',
        'inputModalities.document',
        'outputModalities.audio',
        'image.generation',
        'image.editing',
      ]),
    );
  });

  test('validation does not submit, execution returns the host result',
      () async {
    final arguments = await handler.normalizeArguments(
      rawArguments: _submission,
      userMessage: 'Choose a model that can use tools.',
      history: const [],
      now: now,
    );
    expect(arguments.isValid, isTrue);
    expect(received, isEmpty);
    final result = await handler.execute(ToolExecutionContext(
      groupId: 18,
      toolName: _name,
      arguments: arguments.normalizedArguments,
      history: const [],
      now: now,
    ));
    expect(result, same(accepted));
    expect(received.single, _submission);
  });

  test('empty lists can report that no model or observation was supported',
      () async {
    final arguments = await handler.normalizeArguments(
      rawArguments: const {'recommendations': [], 'observations': []},
      userMessage: 'Find a voice-capable model.',
      history: const [],
      now: now,
    );
    expect(arguments.isValid, isTrue);
    expect(received, isEmpty);
  });

  test('rejects unknown fields and malformed values before host execution',
      () async {
    for (final input in <Map<String, dynamic>>[
      {},
      {..._submission, 'final_delivery': true},
      {..._submission, 'recommendations': 'not an array'},
      {
        ..._submission,
        'recommendations': [
          {..._recommendation, 'role': 'arbitrary_role'},
        ],
      },
      {
        ..._submission,
        'recommendations': [
          {
            ..._recommendation,
            'evidenceIds': [42]
          },
        ],
      },
      {
        ..._submission,
        'observations': [
          {..._observation, 'value': 'false'},
        ],
      },
      {
        ..._submission,
        'observations': [
          {..._observation, 'field': 'arbitraryField'},
        ],
      },
      {
        ..._submission,
        'observations': [
          {..._observation, 'unexpected': true},
        ],
      },
    ]) {
      final arguments = await handler.normalizeArguments(
        rawArguments: input,
        userMessage: '',
        history: const [],
        now: now,
      );
      expect(arguments.isValid, isFalse);
      expect(arguments.errorCode, 'invalid_model_recommendation');
    }
    expect(received, isEmpty);
  });

  test('a host domain rejection remains a failed tool result', () async {
    const rejection = ToolResult(
      toolName: _name,
      status: ToolExecutionStatus.failure,
      errorMessage: 'unknown_catalog_model',
    );
    final rejecting = SubmitModelRecommendationToolHandler(
      submit: (_) => rejection,
    );
    final result = await rejecting.execute(ToolExecutionContext(
      groupId: 18,
      toolName: _name,
      arguments: _submission,
      history: const [],
      now: now,
    ));
    expect(result, same(rejection));
  });
}
