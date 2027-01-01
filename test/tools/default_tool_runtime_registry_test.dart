@Tags(['unit'])
library;

import 'dart:async';
import 'dart:io';

import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/llm_local_defaults.dart';
import 'package:ai_chat/services/assistant_profile_store.dart';
import 'package:ai_chat/services/assistant_worker_capabilities.dart';
import 'package:ai_chat/services/location/host_location_service.dart';
import 'package:ai_chat/services/mcp/deep_wiki_connection.dart';
import 'package:ai_chat/services/skills/skill_runtime_service.dart';
import 'package:ai_chat/services/skills/skill_storage_service.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/services/vision/host_vision_service.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/core/tool_runtime_registry.dart';
import 'package:ai_chat/tools/default_tool_runtime_registry.dart';
import 'package:ai_chat/tools/handlers/create_artifact_guideline_tool_handler.dart';
import 'package:ai_chat/tools/handlers/deep_wiki_structure_tool_handler.dart';
import 'package:ai_chat/tools/handlers/extract_image_text_tool_handler.dart';
import 'package:ai_chat/tools/handlers/get_current_location_tool_handler.dart';
import 'package:ai_chat/tools/handlers/scan_image_code_tool_handler.dart';
import 'package:ai_chat/tools/handlers/update_assistant_personality_tool_handler.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../testing/testing.dart';

void main() {
  test('single, batched and photo searches share slots within one execution',
      () async {
    final release = Completer<void>();
    final fail = Completer<void>();
    final started = <String>[];
    final executor = ToolExecutor(
      chatStorage: FakeChatStorage(),
      webSearcher: ({
        required query,
        maxResults,
        includeImages = false,
        options,
      }) async {
        started.add(query);
        await (query == 'a' ? fail.future : release.future);
        return ToolResult(
          toolName: 'web_search',
          status: ToolExecutionStatus.success,
          data: {
            if (includeImages)
              'images': [
                {'url': 'https://example.org/$query.jpg', 'description': query},
              ]
            else
              'results': [
                {'url': 'https://example.org/$query', 'title': query},
              ],
          },
        );
      },
    );
    final registry = buildDefaultToolRuntimeRegistry(
      toolExecutor: executor,
      maxConcurrentSearchRequests: 5,
    );
    Future<ToolResult> run(String tool, Map<String, dynamic> arguments,
        {bool separate = false}) {
      final scope = separate
          ? buildDefaultToolRuntimeRegistry(
              toolExecutor: executor, maxConcurrentSearchRequests: 5)
          : registry;
      return scope.findHandler(tool)!.execute(ToolExecutionContext(
            groupId: separate ? 2 : 1,
            toolName: tool,
            arguments: arguments,
            history: const [],
            now: DateTime(2026),
          ));
    }

    final batch = run('web_search', {
      'queries': ['a', 'b', 'c', 'd'],
      'maxResults': 4,
    });
    final queued = run('web_search', {
      'queries': ['e', 'f'],
      'maxResults': 2,
    });
    final single = run('web_search', {'query': 'single'});
    final photos = [
      for (final subject in ['fir', 'lake'])
        run('image_search', {'query': subject}),
    ];
    final other = run('web_search', {'query': 'other'}, separate: true);
    expect(started, unorderedEquals(['a', 'b', 'c', 'd', 'single', 'other']));

    // A thrown provider error frees exactly one slot for the next request.
    fail.completeError(StateError('unavailable'));
    await Future<void>.delayed(Duration.zero);
    expect(started, hasLength(7));
    expect(started.last, 'fir');
    release.complete();
    expect((await batch).data['results'], hasLength(3));
    expect((await queued).data['results'], hasLength(2));
    expect((await single).status, ToolExecutionStatus.success);
    expect((await other).status, ToolExecutionStatus.success);
    final results = await Future.wait(photos);
    expect(
      results.map((r) => (r.data['images'] as List).single['description']),
      ['fir', 'lake'],
    );
    expect(
      started,
      unorderedEquals(
          ['a', 'b', 'c', 'd', 'e', 'f', 'single', 'other', 'fir', 'lake']),
    );
  });

  test('default registry passes the webpage extraction prompt to the fetcher',
      () async {
    final captured = <(int, String, String)>[];
    final registry = buildDefaultToolRuntimeRegistry(
      toolExecutor: ToolExecutor(
        chatStorage: FakeChatStorage(),
        webpageFetcher: ({
          required groupId,
          required url,
          required prompt,
          sideRuntimeConfigOverride,
        }) async {
          captured.add((groupId, url, prompt));
          return const ToolResult(
            toolName: 'fetch_webpage',
            status: ToolExecutionStatus.success,
          );
        },
      ),
    );
    const url = 'https://example.org/schedule';
    const prompt = '只提取工作日开放时间和时区。';
    final handler = registry.findHandler('fetch_webpage')!;
    await handler.execute(ToolExecutionContext(
      groupId: 27,
      toolName: 'fetch_webpage',
      arguments: const {'url': url, 'prompt': prompt},
      history: const [],
      now: DateTime(2026),
      cwd: '/',
    ));
    expect(captured, [(27, url, prompt)]);
  });

  test('default runtime registry exposes ask_user_question to planner', () {
    final registry = buildDefaultToolRuntimeRegistry(
      toolExecutor: ToolExecutor(chatStorage: FakeChatStorage()),
    );

    final definitions = registry.getDefinitionsForPlatform('android');

    expect(
      definitions.map((item) => item.name),
      contains('ask_user_question'),
    );
    expect(
      definitions.map((item) => item.name),
      contains('Delete'),
    );
  });

  test('default runtime registry exposes generate_image to planner', () {
    final registry = buildDefaultToolRuntimeRegistry(
      toolExecutor: ToolExecutor(chatStorage: FakeChatStorage()),
    );

    final definitions = registry.getDefinitionsForPlatform('android');

    expect(
      definitions.map((item) => item.name),
      contains('generate_image'),
    );
  });

  test('DeepWiki requires host registration and is excluded from Web',
      () async {
    SharedPreferences.setMockInitialValues({});
    final connection = DeepWikiConnection(
        settings: AppSettingsRepository(await SharedPreferences.getInstance(),
            localDefaultsLoader: () async => null));
    addTearDown(connection.close);
    final executor = ToolExecutor(chatStorage: FakeChatStorage());
    final missing = buildDefaultToolRuntimeRegistry(toolExecutor: executor);
    expect(missing.findHandler(DeepWikiStructureToolHandler.name), isNull);

    final handler = DeepWikiStructureToolHandler(connection: connection);
    final registry = buildDefaultToolRuntimeRegistry(
        toolExecutor: executor, deepWikiStructureHandler: handler);
    expect(
        registry.findHandler(DeepWikiStructureToolHandler.name), same(handler));
    expect(
        registry.getDefinitionsForPlatform('android').map((tool) => tool.name),
        contains(DeepWikiStructureToolHandler.name));
    expect(registry.getDefinitionsForPlatform('web').map((tool) => tool.name),
        isNot(contains(DeepWikiStructureToolHandler.name)));
  });

  test('a registered assistant personality proposal reaches native planners',
      () {
    const name = UpdateAssistantPersonalityToolHandler.name;
    final executor = ToolExecutor(chatStorage: FakeChatStorage());
    final ordinaryChat =
        buildDefaultToolRuntimeRegistry(toolExecutor: executor);
    final assistantChat = buildDefaultToolRuntimeRegistry(
      toolExecutor: executor,
      updateAssistantPersonalityHandler: UpdateAssistantPersonalityToolHandler(
        store: AssistantProfileStore(),
        executionOwner: () => null,
        ownsExecution: () => true,
      ),
    );

    expect(ordinaryChat.findHandler(name), isNull);
    for (final platform in ['android', 'ios', 'macos', 'web']) {
      final personalityOptions = assistantChat
          .getDefinitionsForPlatform(platform)
          .where((tool) => tool.name == name);
      expect(personalityOptions, hasLength(1), reason: platform);
      expect(personalityOptions.single.requiresConfirmation, isTrue,
          reason: platform);
      expect(personalityOptions.single.requiresExplicitApproval, isFalse,
          reason: platform);
    }
    for (final platform in ['windows', 'linux']) {
      expect(
        assistantChat
            .getDefinitionsForPlatform(platform)
            .map((tool) => tool.name),
        isNot(contains(name)),
        reason: platform,
      );
    }
  });

  test('delegated work exposes its web research and question tools on macOS',
      () {
    const workerTools = ['web_search', 'fetch_webpage', 'ask_user_question'];
    final chatRegistry = buildDefaultToolRuntimeRegistry(
      toolExecutor: ToolExecutor(chatStorage: FakeChatStorage()),
    );
    final workerRegistry = ToolRuntimeRegistry(
      handlers: [
        for (final name in workerTools) chatRegistry.findHandler(name)!
      ],
    );

    final visibleTools = workerRegistry.getDefinitionsForPlatform('macos');
    expect(visibleTools.map((tool) => tool.name), unorderedEquals(workerTools));
  });

  test(
      'generate_image uses configured image provider instead of the seeded chat provider',
      () async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final settingsRepository = AppSettingsRepository(
      preferences,
      localDefaultsLoader: () async => const LlmLocalDefaults(
        defaultProviderId: 'chat-provider',
        defaultModelId: 'chat-model',
        providers: [
          LlmProviderConfig(
            id: 'chat-provider',
            name: 'Chat Provider',
            apiKey: 'chat-key',
            baseUrl: 'https://chat.example/v1',
            models: [
              LlmProviderModel(id: 'chat-model', name: 'Chat Model'),
            ],
          ),
          LlmProviderConfig(
            id: 'beehears',
            name: 'Beehears',
            apiKey: 'image-key',
            baseUrl: 'https://ai.beehears.com/v1',
            models: [
              LlmProviderModel(
                id: 'gpt-image-2',
                name: 'GPT Image 2',
                supportsImageGeneration: true,
              ),
            ],
          ),
        ],
        additionalConfig: {
          'image_generation.default_provider_id': 'beehears',
          'image_generation.default_model_id': 'gpt-image-2',
        },
      ),
    );
    Map<String, dynamic>? captured;
    final registry = buildDefaultToolRuntimeRegistry(
      toolExecutor: ToolExecutor(
        chatStorage: FakeChatStorage(),
        imageGenerator: ({
          required prompt,
          required model,
          required size,
          required quality,
          format,
          background,
          provider,
          apiKey,
          baseUrl,
        }) async {
          captured = {
            'prompt': prompt,
            'model': model,
            'size': size,
            'quality': quality,
            'provider': provider,
            'apiKey': apiKey,
            'baseUrl': baseUrl,
          };
          return const ToolResult(
            toolName: 'generate_image',
            status: ToolExecutionStatus.success,
            summary: '已生成图片',
          );
        },
      ),
      appSettingsRepository: settingsRepository,
    );

    final handler = registry.findHandler('generate_image')!;
    await handler.execute(
      ToolExecutionContext(
        groupId: 1,
        toolName: 'generate_image',
        arguments: const {
          'prompt': 'A paper-cut orange fox',
          'size': '1024x1024',
        },
        history: const <ChatMessage>[],
        now: DateTime(2026, 6, 12),
        cwd: '/',
      ),
    );

    expect(captured, {
      'prompt': 'A paper-cut orange fox',
      'model': 'gpt-image-2',
      'size': '1024x1024',
      'quality': 'medium',
      'provider': 'beehears',
      'apiKey': 'image-key',
      'baseUrl': 'https://ai.beehears.com/v1',
    });
  });

  test('generate_image fails without configured image provider', () async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final settingsRepository = AppSettingsRepository(
      preferences,
      localDefaultsLoader: () async => const LlmLocalDefaults(
        defaultProviderId: 'chat-provider',
        defaultModelId: 'chat-model',
        providers: [
          LlmProviderConfig(
            id: 'chat-provider',
            name: 'Chat Provider',
            apiKey: 'chat-key',
            baseUrl: 'https://chat.example/v1',
            models: [
              LlmProviderModel(
                id: 'chat-model',
                name: 'Chat Model',
                supportsImageInput: true,
              ),
            ],
          ),
        ],
      ),
    );
    var generatorCalled = false;
    final registry = buildDefaultToolRuntimeRegistry(
      toolExecutor: ToolExecutor(
        chatStorage: FakeChatStorage(),
        imageGenerator: ({
          required prompt,
          required model,
          required size,
          required quality,
          format,
          background,
          provider,
          apiKey,
          baseUrl,
        }) async {
          generatorCalled = true;
          return const ToolResult(
            toolName: 'generate_image',
            status: ToolExecutionStatus.success,
            summary: '已生成图片',
          );
        },
      ),
      appSettingsRepository: settingsRepository,
    );

    final handler = registry.findHandler('generate_image')!;
    final result = await handler.execute(
      ToolExecutionContext(
        groupId: 1,
        toolName: 'generate_image',
        arguments: const {
          'prompt': 'A paper-cut orange fox',
          'size': '1024x1024',
        },
        history: const <ChatMessage>[],
        now: DateTime(2026, 6, 12),
        cwd: '/',
      ),
    );

    expect(generatorCalled, isFalse);
    expect(result.status, ToolExecutionStatus.failure);
    expect(result.errorMessage, 'image_generation_not_configured');
  });

  test('default runtime registry exposes skill tool to planner', () async {
    final tempDir =
        await Directory.systemTemp.createTemp('tool-registry-skill-');
    addTearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });
    final storageService = SkillStorageService(
      rootDirectoryProvider: () async => tempDir,
    );
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final settingsRepository = AppSettingsRepository(
      preferences,
      localDefaultsLoader: () async => null,
    );
    final skillRuntimeService = SkillRuntimeService(
      storageService: storageService,
      settingsRepository: settingsRepository,
    );

    final registry = buildDefaultToolRuntimeRegistry(
      toolExecutor: ToolExecutor(chatStorage: FakeChatStorage()),
      skillRuntimeService: skillRuntimeService,
    );

    final definitions = registry.getDefinitionsForPlatform('android');

    expect(
      definitions.map((item) => item.name),
      contains('skill'),
    );
  });

  test(
      'default runtime registry exposes create_visualization guideline when wired',
      () {
    final registry = buildDefaultToolRuntimeRegistry(
      toolExecutor: ToolExecutor(chatStorage: FakeChatStorage()),
      createArtifactGuidelineHandler: CreateArtifactGuidelineToolHandler(
        activeThemeSpecProvider: () => AppThemeSpec.claude(),
      ),
    );

    final definitions = registry.getDefinitionsForPlatform('android');

    expect(
      definitions.map((item) => item.name),
      contains('create_visualization__guideline'),
    );
  });

  group('Shared host capability gating (location & vision)', () {
    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
    });

    test('omits location and vision tools on unsupported desktop/web hosts by default',
        () {
      for (final desktop in const [
        TargetPlatform.macOS,
        TargetPlatform.windows,
        TargetPlatform.linux,
      ]) {
        debugDefaultTargetPlatformOverride = desktop;
        final registry = buildDefaultToolRuntimeRegistry(
          toolExecutor: ToolExecutor(chatStorage: FakeChatStorage()),
        );
        expect(registry.findHandler(GetCurrentLocationToolHandler.toolName),
            isNull,
            reason: '$desktop');
        expect(registry.findHandler(ExtractImageTextToolHandler.toolName),
            isNull,
            reason: '$desktop');
        expect(registry.findHandler(ScanImageCodeToolHandler.toolName), isNull,
            reason: '$desktop');
      }
    });

    test('registers location and vision tools on mobile hosts and hides them from web/desktop definitions',
        () {
      for (final mobile in const [TargetPlatform.android, TargetPlatform.iOS]) {
        debugDefaultTargetPlatformOverride = mobile;
        final registry = buildDefaultToolRuntimeRegistry(
          toolExecutor: ToolExecutor(chatStorage: FakeChatStorage()),
        );
        expect(
          registry.findHandler(GetCurrentLocationToolHandler.toolName),
          isNotNull,
          reason: '$mobile',
        );
        expect(
          registry.findHandler(ExtractImageTextToolHandler.toolName),
          isNotNull,
          reason: '$mobile',
        );
        expect(
          registry.findHandler(ScanImageCodeToolHandler.toolName),
          isNotNull,
          reason: '$mobile',
        );

        for (final supported in const ['android', 'ios']) {
          final names = registry
              .getDefinitionsForPlatform(supported)
              .map((d) => d.name);
          expect(
            names,
            containsAll(const [
              GetCurrentLocationToolHandler.toolName,
              ExtractImageTextToolHandler.toolName,
              ScanImageCodeToolHandler.toolName,
            ]),
          );
        }
        for (final unsupported in const ['web', 'macos', 'windows', 'linux']) {
          final names = registry
              .getDefinitionsForPlatform(unsupported)
              .map((d) => d.name);
          expect(names, isNot(contains(GetCurrentLocationToolHandler.toolName)));
          expect(names, isNot(contains(ExtractImageTextToolHandler.toolName)));
          expect(names, isNot(contains(ScanImageCodeToolHandler.toolName)));
        }
      }
    });

    test('supports explicit flags, injected services, and explicit disable override',
        () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;

      const locationChannel = MethodChannel('test/registry_location');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(locationChannel, (call) async {
        if (call.method == HostLocationService.getCurrentLocationMethod) {
          return {
            'status': 'ok',
            'latitude': 31.23,
            'longitude': 121.47,
            'coordSystem': 'wgs84',
            'effectivePrecision': 'coarse',
            'accuracyMeters': 1200.0,
          };
        }
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(locationChannel, null);
      });

      final injectedLocation = HostLocationService(channel: locationChannel);
      final injectedVision = HostVisionService(isPlatformSupported: () => true);

      // Explicitly injected services enable registration even on non-mobile host.
      final injectedRegistry = buildDefaultToolRuntimeRegistry(
        toolExecutor: ToolExecutor(chatStorage: FakeChatStorage()),
        hostLocationService: injectedLocation,
        hostVisionService: injectedVision,
      );
      final locationHandler =
          injectedRegistry.findHandler(GetCurrentLocationToolHandler.toolName)!;
      expect(
        injectedRegistry.findHandler(ExtractImageTextToolHandler.toolName),
        isNotNull,
      );
      expect(
        injectedRegistry.findHandler(ScanImageCodeToolHandler.toolName),
        isNotNull,
      );

      final locationResult = await locationHandler.execute(
        ToolExecutionContext(
          groupId: 1,
          toolName: GetCurrentLocationToolHandler.toolName,
          arguments: const {'precision': 'coarse'},
          history: const <ChatMessage>[],
          now: DateTime.utc(2027, 1, 1),
        ),
      );
      expect(locationResult.status, ToolExecutionStatus.success);
      expect(locationResult.data['latitude'], 31.23);

      // Explicit supportsLocation/supportsVision=false overrides injected services.
      final disabledRegistry = buildDefaultToolRuntimeRegistry(
        toolExecutor: ToolExecutor(chatStorage: FakeChatStorage()),
        hostLocationService: injectedLocation,
        hostVisionService: injectedVision,
        supportsLocation: false,
        supportsVision: false,
      );
      expect(
        disabledRegistry.findHandler(GetCurrentLocationToolHandler.toolName),
        isNull,
      );
      expect(
        disabledRegistry.findHandler(ExtractImageTextToolHandler.toolName),
        isNull,
      );
      expect(
        disabledRegistry.findHandler(ScanImageCodeToolHandler.toolName),
        isNull,
      );

      // Delegated assistant worker registry built with supportsLocation: false
      // (matching start_app.dart) omits interactive location while retaining
      // offline read-only vision tools.
      final workerChatRegistry = buildDefaultToolRuntimeRegistry(
        toolExecutor: ToolExecutor(chatStorage: FakeChatStorage()),
        hostLocationService: null,
        supportsLocation: false,
        hostVisionService: injectedVision,
        supportsVision: true,
      );
      final workerRegistry = buildAssistantWorkerToolRegistry(
        chatRegistry: workerChatRegistry,
      );
      expect(
        workerRegistry.findHandler(GetCurrentLocationToolHandler.toolName),
        isNull,
      );
      expect(
        workerRegistry.findHandler(ExtractImageTextToolHandler.toolName),
        isNotNull,
      );
      expect(
        workerRegistry.findHandler(ScanImageCodeToolHandler.toolName),
        isNotNull,
      );
    });
  });
}
