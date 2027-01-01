import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ai_chat/repositories/llm_local_defaults.dart';
import 'package:ai_chat/models/llm/api_protocol_resolver.dart';

import 'headless_live_provider_matrix.dart';
import 'local_test_provider_selector.dart';
import 'package:ai_chat/models/chat_turn.dart';

void main() {
  test('live suites require a non-empty provider for their own protocol', () {
    const keys = {
      ChatTurnProviderStyle.openaiChatCompletions:
          'HEADLESS_LIVE_PROVIDER_CHAT_COMPLETIONS',
      ChatTurnProviderStyle.openaiResponses: 'HEADLESS_LIVE_PROVIDER_RESPONSES',
      ChatTurnProviderStyle.anthropicMessages:
          'HEADLESS_LIVE_PROVIDER_ANTHROPIC',
      ChatTurnProviderStyle.geminiGenerateContent:
          'HEADLESS_LIVE_PROVIDER_GEMINI',
    };
    for (final style in ChatTurnProviderStyle.values) {
      expect(isHeadlessLiveEnabled(style, environment: const {}), isFalse);
      expect(
          isHeadlessLiveEnabled(style, environment: {
            keys[style]!: '  ',
            'HEADLESS_LIVE_INLINE_COMPONENTS': '1',
            'LIVE_LLM_LOCAL_DEFAULTS_PATH': 'fixture.json',
          }),
          isFalse);
      for (final entry in keys.entries) {
        expect(
          isHeadlessLiveEnabled(style, environment: {entry.value: 'provider'}),
          style == entry.key,
        );
      }
    }
  });

  test('missing, blank or invalid live overrides never use another config', () {
    final dir = Directory.systemTemp.createTempSync('live-selection-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final fallback = File('${dir.path}/fallback.json')..writeAsStringSync('{}');
    LlmLocalDefaults read(String path) => loadInjectedLocalDefaults(
          environment: {
            'LIVE_LLM_LOCAL_DEFAULTS_PATH': path,
            'LOCAL_DEFAULTS_PATH': fallback.path,
          },
          defaultPath: fallback.path,
        );
    expect(() => read(' '), throwsStateError);
    expect(() => read('${dir.path}/absent.json'), throwsStateError);
    final malformed = File('${dir.path}/broken.json')
      ..writeAsStringSync('private text');
    expect(
        () => read(malformed.path),
        throwsA(isA<FormatException>().having(
          (e) => e.toString(),
          'redacted input',
          isNot(contains('private text')),
        )));
  });

  test('a named account comes only from the selected live configuration', () {
    final dir = Directory.systemTemp.createTempSync('live-selection-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final fixture = File('${dir.path}/defaults.json')
      ..writeAsStringSync(jsonEncode({
        'providers': [
          {
            'id': 'codex-custom-responses',
            'name': 'Responses fixture',
            'api_key': 'fixture',
            'base_url': 'https://example.com/v1/responses',
            'models': [
              {'id': 'fixture', 'name': 'fixture'}
            ],
          }
        ],
      }));
    final paths = <String>[];
    final defaults = IOOverrides.runZoned(
      () => loadInjectedLocalDefaults(
        environment: {'LIVE_LLM_LOCAL_DEFAULTS_PATH': fixture.path},
      ),
      createFile: (path) {
        paths.add(path);
        return fixture;
      },
    );
    expect(paths, [fixture.path]);
    final selection = selectHeadlessLiveProvider(
      defaults: defaults,
      style: ChatTurnProviderStyle.openaiResponses,
      environment: const {
        'HEADLESS_LIVE_PROVIDER_RESPONSES': 'codex-custom-responses'
      },
    );
    expect(selection.provider.apiKey, 'fixture');
  });

  test('the selected account must match the requested live protocol', () {
    final defaults = LlmLocalDefaults.fromJson({
      'default_provider_id': 'explicit',
      'providers': [
        {
          'id': 'explicit',
          'name': 'Explicit style',
          'api_style': 'anthropicMessages',
          'base_url': 'https://example.com/v1',
          'models': [
            {'id': 'test', 'name': 'test'}
          ],
        },
      ],
    });
    for (final env in const <Map<String, String>>[
      {},
      {'HEADLESS_LIVE_PROVIDER_RESPONSES': 'explicit'},
      {'HEADLESS_LIVE_PROVIDER_RESPONSES': 'missing'},
    ]) {
      expect(
          () => selectHeadlessLiveProvider(
                defaults: defaults,
                style: ChatTurnProviderStyle.openaiResponses,
                environment: env,
              ),
          throwsStateError);
    }
    final selection = selectHeadlessLiveProvider(
      defaults: defaults,
      style: ChatTurnProviderStyle.anthropicMessages,
      environment: const {'HEADLESS_LIVE_PROVIDER_ANTHROPIC': 'explicit'},
    );
    expect(selection.provider.id, 'explicit');
  });

  test('matrix explicitly includes default responses provider profile', () {
    final profile = headlessLiveProviderMatrix['beehears-responses'];
    expect(profile, isNotNull);
    expect(
      profile!.askUserInteraction,
      StructuredCheckpointExpectation.required,
    );
    expect(
      profile.toolConfirmation,
      StructuredCheckpointExpectation.required,
    );
    expect(
      profile.multiToolContinuation,
      StructuredCheckpointExpectation.required,
    );
  });

  test('matrix explicitly includes preferred chat completions provider profile',
      () {
    final profile =
        headlessLiveProviderMatrix['minimax-openai-chat-completions'];
    expect(profile, isNotNull);
    expect(
      profile!.askUserInteraction,
      StructuredCheckpointExpectation.opportunistic,
    );
    expect(
      profile.toolConfirmation,
      StructuredCheckpointExpectation.required,
    );
    expect(
      profile.multiToolContinuation,
      StructuredCheckpointExpectation.opportunistic,
    );
  });

  test('matrix marks deepseek anthropic as required ask-user provider', () {
    final profile = headlessLiveProviderMatrix['deepseek-anthropic'];
    expect(profile, isNotNull);
    expect(
      profile!.askUserInteraction,
      StructuredCheckpointExpectation.required,
    );
    expect(
      profile.toolConfirmation,
      StructuredCheckpointExpectation.opportunistic,
    );
    expect(
      profile.multiToolContinuation,
      StructuredCheckpointExpectation.required,
    );
  });

  test('matrix marks minimax anthropic checkpoints as opportunistic', () {
    final profile = headlessLiveProviderMatrix['minimax-anthropic'];
    expect(profile, isNotNull);
    expect(
      profile!.askUserInteraction,
      StructuredCheckpointExpectation.opportunistic,
    );
    expect(
      profile.toolConfirmation,
      StructuredCheckpointExpectation.opportunistic,
    );
    expect(
      profile.multiToolContinuation,
      StructuredCheckpointExpectation.opportunistic,
    );
  });

  test('legacy provider override ids resolve to current chat completions ids',
      () {
    final defaults = LlmLocalDefaults.fromJson({
      'providers': [
        {
          'id': 'minimax-openai-chat-completions',
          'name': 'MiniMax OpenAI Chat Completions',
          'api_key': 'sk-test',
          'base_url': 'https://api.minimaxi.com/v1/chat/completions',
          'models': [
            {'id': 'MiniMax-M2.5', 'name': 'MiniMax M2.5'},
          ],
        },
      ],
    });

    final selection = selectHeadlessLiveProvider(
      defaults: defaults,
      style: ChatTurnProviderStyle.openaiChatCompletions,
      environment: const {
        'HEADLESS_LIVE_PROVIDER_CHAT_COMPLETIONS': 'minimax-openai',
      },
    );

    expect(selection.provider.id, 'minimax-openai-chat-completions');
    expect(selection.selectionReason, contains('alias=minimax-openai'));
  });

  test(
      'loadInjectedLocalDefaults selects a valid responses provider from injected defaults',
      () {
    final tempDir = Directory.systemTemp.createTempSync(
      'headless_live_provider_matrix_test.',
    );
    addTearDown(() => tempDir.deleteSync(recursive: true));
    final defaultsFile = File('${tempDir.path}/local_defaults.json');
    defaultsFile.writeAsStringSync(
      jsonEncode({
        'default_provider_id': 'test-responses',
        'providers': [
          {
            'id': 'test-responses',
            'name': 'Test Responses',
            'api_key': 'sk-test',
            'base_url': 'https://example.com/v1/responses',
            'models': [
              {'id': 'test-model', 'name': 'Test Model'},
            ],
          },
        ],
      }),
    );

    final defaults = loadInjectedLocalDefaults(
      environment: {'LIVE_LLM_LOCAL_DEFAULTS_PATH': defaultsFile.path},
    );

    expect(
        defaults.providers.map((provider) => provider.id), ['test-responses']);

    final selection = selectHeadlessLiveProvider(
      defaults: defaults,
      style: ChatTurnProviderStyle.openaiResponses,
      environment: const {'HEADLESS_LIVE_PROVIDER_RESPONSES': 'test-responses'},
    );

    expect(
      defaults.providers.map((provider) => provider.id),
      contains(selection.provider.id),
    );
    expect(
      const ApiProtocolResolver().resolveStyle(selection.provider.baseUrl),
      ApiStyle.responses,
    );
  });

  test('matrix marks codex custom responses tool confirmation as opportunistic',
      () {
    final profile = headlessLiveProviderMatrix['codex-custom-responses'];
    expect(profile, isNotNull);
    expect(
      profile!.askUserInteraction,
      StructuredCheckpointExpectation.required,
    );
    expect(
      profile.toolConfirmation,
      StructuredCheckpointExpectation.opportunistic,
    );
    expect(
      profile.multiToolContinuation,
      StructuredCheckpointExpectation.required,
    );
  });
}
