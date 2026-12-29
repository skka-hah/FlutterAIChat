import 'dart:convert';

import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/models/llm/model_capability_override.dart';
import 'package:ai_chat/models/llm/model_features.dart';
import 'package:ai_chat/models/tool/tool_definition.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/llm_model_discovery_service.dart';
import 'package:ai_chat/services/model_recommendation_service.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/handlers/submit_model_recommendation_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _name = SubmitModelRecommendationToolHandler.toolName;
const _recommendation = {
  'modelId': 'catalog-model',
  'family': 'Example family',
  'roles': ['primary', 'side'],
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
      allOf(contains('已读页面'), contains('系列和档位'), contains('只占一行')),
    );
    final schema = definition.toPlannerJsonSchema();
    expect(schema['required'], ['recommendations', 'observations']);
    expect(schema['additionalProperties'], isFalse);
    final fields = schema['properties'] as Map<String, dynamic>;
    expect(fields.keys, unorderedEquals(['recommendations', 'observations']));
    final recommendation = fields['recommendations']['items'];
    expect(recommendation['additionalProperties'], isFalse);
    expect(recommendation['required'],
        ['modelId', 'family', 'roles', 'reason', 'evidenceIds']);
    expect(recommendation['properties']['family']['type'], 'string');
    final roles = recommendation['properties']['roles'];
    expect(roles['type'], 'array');
    expect(roles.containsKey('minItems'), isFalse);
    expect(roles['items']['enum'], ['primary', 'side', 'imageGeneration']);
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
      for (final invalidRoles in [
        'primary',
        ['primary', 'primary'],
        ['arbitrary_role'],
      ])
        {
          ..._submission,
          'recommendations': [
            {..._recommendation, 'roles': invalidRoles},
          ],
        },
      {
        ..._submission,
        'recommendations': [
          {..._recommendation, 'family': 'a' * 65}
        ],
      },
      {
        ..._submission,
        'recommendations': [
          {..._recommendation}..remove('family'),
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

  group('frozen catalog validation', () {
    late ModelRecommendationTask task;

    setUp(() async {
      const provider = LlmProviderConfig(
        id: 'example',
        name: 'Example',
        baseUrl: 'https://models.example.org/v1/chat/completions',
        apiKey: 'test-only-token',
        apiStyle: ApiStyle.chatCompletions,
        models: [
          LlmProviderModel(
            id: 'luna-small',
            name: 'Luna Small',
            capabilityOverride: ModelCapabilityOverride(
              features:
                  ModelFeatures(image: ImageModelFeatures(generation: false)),
            ),
          ),
        ],
      );
      final client = MockClient((request) async => http.Response(
            jsonEncode({
              'data': [
                for (final modelId in [
                  'astra-new',
                  'astra-current',
                  'sol-reasoning',
                  'terra-standard',
                  'luna-small',
                  'google/gemini-nano-banana-3',
                ])
                  {'id': modelId},
              ],
            }),
            200,
          ));
      addTearDown(client.close);
      final catalog =
          await LlmModelDiscoveryService(httpClient: client).discoverCatalog(
        provider: provider,
        timeLimit: const Duration(seconds: 2),
        maxPages: 1,
      );
      task = ModelRecommendationTask(
        provider: provider,
        catalog: catalog,
        maxRecommendations: 4,
      );
    });

    test('preserves distinct variants, including those with unverified roles',
        () async {
      final lineup = [
        _row('astra-new', family: 'Astra', roles: ['primary', 'side']),
        _row('astra-current', family: 'Astra'),
        _row('sol-reasoning', family: 'Sol'),
        _row('luna-small', family: 'Luna', roles: []),
      ];
      final arguments = await handler.normalizeArguments(
        rawArguments: {'recommendations': lineup, 'observations': []},
        userMessage: '',
        history: const [],
        now: now,
      );
      expect(arguments.isValid, isTrue);
      final result =
          task.validate(arguments.normalizedArguments, evidenceIds: const {});

      expect(result.status, ToolExecutionStatus.success);
      expect(result.data['recommendations'], [
        for (final row in lineup) {...row, 'verificationRequired': true},
      ]);
    });

    test('rejects duplicate IDs, unknown IDs and lineups above the cap', () {
      for (final lineup in [
        [
          _row('astra-new'),
          _row('astra-new', roles: ['side'])
        ],
        [_row('Astra-new')],
        [
          _row('astra-new'),
          _row('astra-current'),
          _row('sol-reasoning'),
          _row('terra-standard'),
          _row('luna-small'),
        ],
      ]) {
        final result = task.validate({
          'recommendations': lineup,
          'observations': [],
        }, evidenceIds: const {});
        expect(result.status, ToolExecutionStatus.failure);
        expect(result.errorMessage, 'invalid_model_recommendation');
      }
    });

    test('rejects image generation when catalog or read evidence says false',
        () {
      final observation = {..._observation, 'modelId': 'sol-reasoning'};
      final catalogReject = task.validate({
        'recommendations': [
          _row('luna-small', roles: ['imageGeneration'])
        ],
        'observations': [],
      }, evidenceIds: const {});
      expect(catalogReject.status, ToolExecutionStatus.failure);

      final webReject = task.validate({
        'recommendations': [
          _row('sol-reasoning', roles: ['primary', 'imageGeneration']),
        ],
        'observations': [observation],
      }, evidenceIds: const {
        'page-1'
      });
      expect(webReject.status, ToolExecutionStatus.failure);

      final chatOnly = task.validate({
        'recommendations': [_row('sol-reasoning')],
        'observations': [observation],
      }, evidenceIds: const {
        'page-1'
      });
      expect(chatOnly.status, ToolExecutionStatus.success);
      expect((chatOnly.data['observations'] as List).single['value'], isFalse);
    });

    test('dedicated image models can join the lineup with image roles', () {
      const modelId = 'google/gemini-nano-banana-3';
      final invalidChat = task.validate({
        'recommendations': [_row(modelId)],
        'observations': [],
      }, evidenceIds: const {});
      expect(invalidChat.status, ToolExecutionStatus.failure);
      final image = task.validate({
        'recommendations': [
          _row(modelId, roles: ['imageGeneration'])
        ],
        'observations': [],
      }, evidenceIds: const {});
      expect(image.status, ToolExecutionStatus.success);
    });
  });
}

Map<String, Object?> _row(
  String id, {
  String family = 'Example family',
  List<String> roles = const ['primary'],
}) =>
    {..._recommendation, 'modelId': id, 'family': family, 'roles': roles};
