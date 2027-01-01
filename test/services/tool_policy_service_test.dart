import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/tool/tool_definition.dart';
import 'package:ai_chat/models/tool/tool_access_snapshot.dart';
import 'package:ai_chat/models/tool/tool_policy.dart';
import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/models/skill/bundled_skill.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/llm_local_defaults.dart';
import 'package:ai_chat/services/location/host_location_service.dart';
import 'package:ai_chat/services/tool_policy_service.dart';
import 'package:ai_chat/tools/handlers/create_personal_task_tool_handler.dart';
import 'package:ai_chat/tools/handlers/delete_tool_handler.dart';
import 'package:ai_chat/tools/handlers/extract_image_text_tool_handler.dart';
import 'package:ai_chat/tools/handlers/get_current_location_tool_handler.dart';
import 'package:ai_chat/tools/handlers/scan_image_code_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('ToolPolicyService', () {
    late AppSettingsRepository repository;
    late ToolPolicyService service;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      repository = AppSettingsRepository(
        preferences,
        localDefaultsLoader: () async => null,
      );
      service = ToolPolicyService(repository: repository);
    });

    test('a scoped action requires first-party activation and approval',
        () async {
      const definition = ToolDefinition(
        name: 'schedule',
        requiredPreinstalledSkillId: skillCreatorId,
        requiresExplicitApproval: true,
      );
      await service.saveExecutionMode(ToolExecutionMode.aggressive);
      await service.trustTool(definition.name);
      Future<ToolPolicyDecision> access(List<ChatEvent> events) async =>
          (await service.resolveToolAccess(definition,
                  currentTurnEvents: events))
              .executionDecision;
      ChatEvent loaded(String path, {String status = 'success'}) => ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 1,
            eventType: ChatEventType.toolResult,
            payloadJson: {
              'toolName': 'skill',
              'status': status,
              'data': {'skillId': skillCreatorId, 'qualifiedPath': path},
            },
          );
      final firstParty = loaded(preinstalledSkillPath(skillCreatorId));
      expect(await access([]), ToolPolicyDecision.blocked);
      expect(await access([loaded('/skills/installed/$skillCreatorId')]),
          ToolPolicyDecision.blocked);
      expect(
          await access([
            loaded(preinstalledSkillPath(skillCreatorId), status: 'failure')
          ]),
          ToolPolicyDecision.blocked);
      expect(
          await access([firstParty]), ToolPolicyDecision.requireConfirmation);
      await repository.disableSkillId(skillCreatorId);
      expect(
          await access([firstParty]), ToolPolicyDecision.requireConfirmation);
    });

    test('an activated personal task can run in conservative mode', () async {
      final definition = CreatePersonalTaskToolHandler(
        schedule: ({
          required title,
          required prompt,
          required runAt,
          required recurrence,
          required requestId,
        }) async =>
            throw StateError('Scheduler is not called by the policy'),
        ownsExecution: () => false,
      ).definition;
      final activation = ChatEvent(
        turnId: 1,
        groupId: 1,
        sequence: 1,
        eventType: ChatEventType.toolResult,
        payloadJson: {
          'toolName': 'skill',
          'status': 'success',
          'data': {
            'skillId': personalTaskSkillId,
            'qualifiedPath': preinstalledSkillPath(personalTaskSkillId),
          },
        },
      );
      Future<ToolAccessSnapshot> access({required bool activated}) =>
          service.resolveToolAccess(definition,
              currentTurnEvents: activated ? [activation] : []);

      await service.saveExecutionMode(ToolExecutionMode.conservative);
      expect((await access(activated: false)).isVisibleToPlanner, isFalse);
      expect((await access(activated: true)).executionDecision,
          ToolPolicyDecision.autoRun);
      await service.blockTool(definition.name);
      expect((await access(activated: true)).executionDecision,
          ToolPolicyDecision.blocked);
      await service.unblockTool(definition.name);
      await repository.disableSkillId(personalTaskSkillId);
      expect((await access(activated: true)).executionDecision,
          ToolPolicyDecision.autoRun);
    });

    test('balanced mode auto-runs read-only tools', () async {
      const searchTool = ToolDefinition(
        name: 'search_chat_history',
        title: '搜索聊天记录',
        parameters: {'query': 'string'},
      );
      const fetchTool = ToolDefinition(
        name: 'fetch_webpage',
        title: '读取网页',
        parameters: {'url': 'string'},
      );

      expect(
        await service.resolveExecutionMode(searchTool),
        ToolPolicyDecision.autoRun,
      );
      expect(
        await service.resolveExecutionMode(fetchTool),
        ToolPolicyDecision.autoRun,
      );
    });

    test(
        'Delete requires per-call approval in aggressive mode with saved trust',
        () async {
      final definition = DeleteToolHandler().definition;
      await service.saveExecutionMode(ToolExecutionMode.aggressive);
      await service.trustTool(definition.name);
      expect(await service.resolveExecutionMode(definition),
          ToolPolicyDecision.requireConfirmation);

      await service.blockTool(definition.name);
      expect(await service.resolveExecutionMode(definition),
          ToolPolicyDecision.blocked);
    });

    test('DeepWiki needs live permission even when trusted', () async {
      const definition = ToolDefinition(name: 'deepwiki_read_structure');
      var available = false;
      final policy = ToolPolicyService(
        repository: repository,
        isDeepWikiAvailable: () async => available,
      );
      await policy.trustTool(definition.name);
      expect((await policy.resolveToolAccess(definition)).isVisibleToPlanner,
          isFalse);
      available = true;
      final connected = await policy.resolveToolAccess(definition);
      expect(connected.isVisibleToPlanner, isTrue);
      expect(connected.executionDecision, ToolPolicyDecision.autoRun);
      await policy.blockTool(definition.name);
      expect((await policy.resolveToolAccess(definition)).executionDecision,
          ToolPolicyDecision.blocked);
      await policy.unblockTool(definition.name);
      available = false;
      expect((await policy.resolveToolAccess(definition)).isVisibleToPlanner,
          isFalse);
      expect((await service.resolveToolAccess(definition)).isVisibleToPlanner,
          isFalse);
    });

    test('balanced mode requires confirmation for side-effect tools', () async {
      const reminderTool = ToolDefinition(
        name: 'create_reminder',
        title: '创建提醒',
        parameters: {'title': 'string'},
        requiresConfirmation: true,
      );

      expect(
        await service.resolveExecutionMode(reminderTool),
        ToolPolicyDecision.requireConfirmation,
      );
    });

    test('trusting a tool promotes it to auto-run', () async {
      const reminderTool = ToolDefinition(
        name: 'create_reminder',
        title: '创建提醒',
        parameters: {'title': 'string'},
        requiresConfirmation: true,
      );

      await service.trustTool(reminderTool.name);

      expect(
        await service.resolveExecutionMode(reminderTool),
        ToolPolicyDecision.autoRun,
      );
      expect(
          await repository.getTrustedToolNames(), contains(reminderTool.name));
    });

    test('untrusting a tool restores confirmation behavior', () async {
      const reminderTool = ToolDefinition(
        name: 'create_reminder',
        title: '创建提醒',
        parameters: {'title': 'string'},
        requiresConfirmation: true,
      );

      await service.trustTool(reminderTool.name);
      await service.untrustTool(reminderTool.name);

      expect(
        await service.resolveExecutionMode(reminderTool),
        ToolPolicyDecision.requireConfirmation,
      );
      expect(await repository.getTrustedToolNames(),
          isNot(contains(reminderTool.name)));
    });

    test('blocking a tool returns blocked policy decision', () async {
      const reminderTool = ToolDefinition(
        name: 'create_reminder',
        title: '创建提醒',
        parameters: {'title': 'string'},
        requiresConfirmation: true,
      );

      await service.blockTool(reminderTool.name);

      expect(
        await service.resolveExecutionMode(reminderTool),
        ToolPolicyDecision.blocked,
      );
      expect(
        await repository.getBlockedToolNames(),
        contains(reminderTool.name),
      );
    });

    test('resolveToolAccess returns shared planner and runtime policy snapshot',
        () async {
      const reminderTool = ToolDefinition(
        name: 'create_reminder',
        title: '创建提醒',
        parameters: {'title': 'string'},
        requiresConfirmation: true,
      );

      final confirmationAccess = await service.resolveToolAccess(reminderTool);
      expect(
        confirmationAccess.executionDecision,
        ToolPolicyDecision.requireConfirmation,
      );
      expect(confirmationAccess.executionPolicyLabel, 'require_confirmation');
      expect(confirmationAccess.isVisibleToPlanner, isTrue);

      await service.blockTool(reminderTool.name);

      final blockedAccess = await service.resolveToolAccess(reminderTool);
      expect(blockedAccess.executionDecision, ToolPolicyDecision.blocked);
      expect(blockedAccess.executionPolicyLabel, 'blocked');
      expect(blockedAccess.isVisibleToPlanner, isFalse);
    });

    test(
        'tool policy outputs stable blocked/require_confirmation/auto_run labels',
        () async {
      const readTool = ToolDefinition(
        name: 'search_chat_history',
        title: '搜索聊天记录',
        parameters: {'query': 'string'},
      );
      const riskyTool = ToolDefinition(
        name: 'create_reminder',
        title: '创建提醒',
        parameters: {'title': 'string'},
        requiresConfirmation: true,
      );

      final autoRunAccess = await service.resolveToolAccess(readTool);
      final confirmationAccess = await service.resolveToolAccess(riskyTool);
      await service.blockTool(riskyTool.name);
      final blockedAccess = await service.resolveToolAccess(riskyTool);

      expect(autoRunAccess.executionPolicyLabel, 'auto_run');
      expect(autoRunAccess.executionDecision, ToolPolicyDecision.autoRun);

      expect(
        confirmationAccess.executionPolicyLabel,
        'require_confirmation',
      );
      expect(
        confirmationAccess.executionDecision,
        ToolPolicyDecision.requireConfirmation,
      );

      expect(blockedAccess.executionPolicyLabel, 'blocked');
      expect(blockedAccess.executionDecision, ToolPolicyDecision.blocked);
    });

    test(
        'tool policy planner visibility stays consistent with execution policy',
        () async {
      const readTool = ToolDefinition(
        name: 'search_chat_history',
        title: '搜索聊天记录',
        parameters: {'query': 'string'},
      );
      const riskyTool = ToolDefinition(
        name: 'create_reminder',
        title: '创建提醒',
        parameters: {'title': 'string'},
        requiresConfirmation: true,
      );

      final visibleAccess = <ToolAccessSnapshot>[
        await service.resolveToolAccess(readTool),
        await service.resolveToolAccess(riskyTool),
      ];
      for (final access in visibleAccess) {
        expect(access.isVisibleToPlanner, isTrue);
        expect(
          access.executionDecision,
          isNot(ToolPolicyDecision.blocked),
        );
        expect(access.executionPolicyLabel, isNot('blocked'));
      }

      await service.blockTool(riskyTool.name);
      final blockedAccess = await service.resolveToolAccess(riskyTool);
      expect(blockedAccess.isVisibleToPlanner, isFalse);
      expect(blockedAccess.executionDecision, ToolPolicyDecision.blocked);
      expect(blockedAccess.executionPolicyLabel, 'blocked');
    });

    test('image search uses default Wikimedia Commons and honors disable/blocks',
        () async {
      const tool = ToolDefinition(name: 'image_search');
      // Enabled out of the box via zero-key Wikimedia Commons.
      expect(
          (await service.resolveToolAccess(tool)).isVisibleToPlanner, isTrue);

      final configured = ToolPolicyService(
          repository:
              AppSettingsRepository(await SharedPreferences.getInstance(),
                  localDefaultsLoader: () async => const LlmLocalDefaults(
                        additionalConfig: {'web_search.tavily_api_key': 'test'},
                      )));
      expect((await configured.resolveToolAccess(tool)).isVisibleToPlanner,
          isTrue);
      for (final name in ['web_search', 'image_search']) {
        await configured.blockTool(name);
        expect((await configured.resolveToolAccess(tool)).isVisibleToPlanner,
            isFalse);
        await configured.unblockTool(name);
      }

      // Disabling Wikimedia Commons with text-only Exa hides image_search.
      final exaOnly = ToolPolicyService(
        repository: AppSettingsRepository(
          await SharedPreferences.getInstance(),
          localDefaultsLoader: () async => const LlmLocalDefaults(
            additionalConfig: {
              'web_search.provider': 'exa',
              'web_search.exa_api_key': 'exa-test',
              'web_search.wikimedia_images_enabled': 'false',
            },
          ),
        ),
      );
      expect(
          (await exaOnly.resolveToolAccess(tool)).isVisibleToPlanner, isFalse);

      // Re-enabling Wikimedia Commons exposes image_search without Tavily.
      final wikimediaEnabled = ToolPolicyService(
        repository: AppSettingsRepository(
          await SharedPreferences.getInstance(),
          localDefaultsLoader: () async => const LlmLocalDefaults(
            additionalConfig: {
              'web_search.provider': 'exa',
              'web_search.exa_api_key': 'exa-test',
              'web_search.wikimedia_images_enabled': 'true',
            },
          ),
        ),
      );
      expect(
        (await wikimediaEnabled.resolveToolAccess(tool)).isVisibleToPlanner,
        isTrue,
      );
    });

    test('generate_image is hidden from planner without image capable model',
        () async {
      const generateImageTool = ToolDefinition(
        name: 'generate_image',
        title: '生成图片',
        parameters: {'prompt': 'string'},
      );

      final access = await service.resolveToolAccess(generateImageTool);

      expect(access.executionDecision, ToolPolicyDecision.blocked);
      expect(access.isVisibleToPlanner, isFalse);
      expect(access.executionPolicyLabel, 'blocked');
    });

    test('generate_image is visible when an image capable model exists',
        () async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final repositoryWithImageModel = AppSettingsRepository(
        preferences,
        localDefaultsLoader: () async => const LlmLocalDefaults(
          providers: [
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
        ),
      );
      final serviceWithImageModel = ToolPolicyService(
        repository: repositoryWithImageModel,
      );
      const generateImageTool = ToolDefinition(
        name: 'generate_image',
        title: '生成图片',
        parameters: {'prompt': 'string'},
      );

      final access =
          await serviceWithImageModel.resolveToolAccess(generateImageTool);

      expect(access.executionDecision, ToolPolicyDecision.autoRun);
      expect(access.isVisibleToPlanner, isTrue);
    });

    test(
        'conservative mode auto-runs only low-risk concurrency-safe reads and interactions',
        () async {
      await service.saveExecutionMode(ToolExecutionMode.conservative);

      const safeReadTool = ToolDefinition(
        name: 'Read',
        isConcurrencySafe: true,
      );
      const userQuestionTool = ToolDefinition(
        name: 'ask_user_question',
        runtimeKind: ToolRuntimeKind.userInteraction,
      );
      const nonConcurrencySafeGenerator = ToolDefinition(
        name: 'create_application',
        isConcurrencySafe: false,
        requiresConfirmation: false,
      );
      const mutatingTool = ToolDefinition(
        name: 'Write',
        isConcurrencySafe: false,
        requiresConfirmation: true,
      );

      expect(
        await service.resolveExecutionMode(safeReadTool),
        ToolPolicyDecision.autoRun,
      );
      expect(
        await service.resolveExecutionMode(userQuestionTool),
        ToolPolicyDecision.autoRun,
      );
      expect(
        await service.resolveExecutionMode(nonConcurrencySafeGenerator),
        ToolPolicyDecision.requireConfirmation,
      );
      expect(
        await service.resolveExecutionMode(mutatingTool),
        ToolPolicyDecision.requireConfirmation,
      );

      // Balanced mode still auto-runs non-confirmation tools like create_application.
      await service.saveExecutionMode(ToolExecutionMode.balanced);
      expect(
        await service.resolveExecutionMode(nonConcurrencySafeGenerator),
        ToolPolicyDecision.autoRun,
      );
      expect(
        await service.resolveExecutionMode(mutatingTool),
        ToolPolicyDecision.requireConfirmation,
      );
    });

    test('phone_* tools auto-run unless blocked or explicitly approval-gated',
        () async {
      await service.saveExecutionMode(ToolExecutionMode.conservative);
      const tapTool = ToolDefinition(
        name: 'phone_tap',
        requiresConfirmation: true,
      );
      expect(
        await service.resolveExecutionMode(tapTool),
        ToolPolicyDecision.autoRun,
      );
      await service.blockTool('phone_tap');
      expect(
        await service.resolveExecutionMode(tapTool),
        ToolPolicyDecision.blocked,
      );

      const explicitPhoneTool = ToolDefinition(
        name: 'phone_sensitive_action',
        requiresExplicitApproval: true,
      );
      await service.saveExecutionMode(ToolExecutionMode.aggressive);
      expect(
        await service.resolveExecutionMode(explicitPhoneTool),
        ToolPolicyDecision.requireConfirmation,
      );
    });

    test(
        'get_current_location requires bound confirmation by default and honors trust/block',
        () async {
      final locationDef = GetCurrentLocationToolHandler(
        locationReader: ({
          precision = LocationPrecision.coarse,
          allowPermissionPrompt = true,
          includeAdminArea = true,
          timeout = HostLocationService.defaultTimeout,
          cancelTrigger,
          isOwnerActive,
        }) async =>
            const LocationReadOutcome(status: LocationReadStatus.unavailable),
      ).definition;

      expect(locationDef.requiresConfirmation, isTrue);
      expect(locationDef.requiresBoundApproval, isTrue);
      expect(locationDef.bindsApprovalTarget, isTrue);
      expect(locationDef.isConcurrencySafe, isFalse);

      // Conservative and balanced modes require user confirmation.
      await service.saveExecutionMode(ToolExecutionMode.conservative);
      expect(
        await service.resolveExecutionMode(locationDef),
        ToolPolicyDecision.requireConfirmation,
      );

      await service.saveExecutionMode(ToolExecutionMode.balanced);
      final balancedAccess = await service.resolveToolAccess(locationDef);
      expect(
        balancedAccess.executionDecision,
        ToolPolicyDecision.requireConfirmation,
      );
      expect(balancedAccess.isVisibleToPlanner, isTrue);

      // Explicit trust promotes to autoRun; untrust restores confirmation.
      await service.trustTool(locationDef.name);
      expect(
        await service.resolveExecutionMode(locationDef),
        ToolPolicyDecision.autoRun,
      );
      await service.untrustTool(locationDef.name);
      expect(
        await service.resolveExecutionMode(locationDef),
        ToolPolicyDecision.requireConfirmation,
      );

      // Aggressive mode auto-runs unless blocked.
      await service.saveExecutionMode(ToolExecutionMode.aggressive);
      expect(
        await service.resolveExecutionMode(locationDef),
        ToolPolicyDecision.autoRun,
      );

      // Blocking hides it from planner and blocks execution even in aggressive mode.
      await service.blockTool(locationDef.name);
      final blockedAccess = await service.resolveToolAccess(locationDef);
      expect(blockedAccess.executionDecision, ToolPolicyDecision.blocked);
      expect(blockedAccess.isVisibleToPlanner, isFalse);
    });

    test(
        'extract_image_text and scan_image_code auto-run read-only across all modes unless blocked',
        () async {
      final visionDefs = [
        ExtractImageTextToolHandler().definition,
        ScanImageCodeToolHandler().definition,
      ];

      for (final def in visionDefs) {
        expect(def.requiresConfirmation, isFalse, reason: def.name);
        expect(def.isConcurrencySafe, isTrue, reason: def.name);
        expect(def.canReadAlongsideQuestion, isTrue, reason: def.name);

        for (final mode in ToolExecutionMode.values) {
          await service.saveExecutionMode(mode);
          final access = await service.resolveToolAccess(def);
          expect(
            access.executionDecision,
            ToolPolicyDecision.autoRun,
            reason: '${def.name} in $mode',
          );
          expect(access.isVisibleToPlanner, isTrue, reason: def.name);
        }

        await service.blockTool(def.name);
        final blocked = await service.resolveToolAccess(def);
        expect(blocked.executionDecision, ToolPolicyDecision.blocked,
            reason: def.name);
        expect(blocked.isVisibleToPlanner, isFalse, reason: def.name);
      }
    });
  });
}
