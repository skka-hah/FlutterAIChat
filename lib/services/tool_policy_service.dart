import '../models/chat_event.dart';
import '../models/tool/tool_access_snapshot.dart';
import '../models/tool/tool_definition.dart';
import '../models/tool/tool_policy.dart';
import '../repositories/app_settings_repository.dart';
import '../tools/handlers/deep_wiki_structure_tool_handler.dart';
import 'image_generation_config_resolver.dart';
import 'skills/skill_invocation_guard.dart';
import 'web_search/web_search_config_resolver.dart';
import '../utils/logger.dart';

class ToolPolicyService {
  static const _tag = 'ToolPolicyService';

  ToolPolicyService({
    required AppSettingsRepository repository,
    Future<bool> Function()? isDeepWikiAvailable,
    Future<bool> Function(String toolName)? isDynamicToolAvailable,
  })  : _repository = repository,
        _isDeepWikiAvailable = isDeepWikiAvailable,
        _isDynamicToolAvailable = isDynamicToolAvailable;

  final AppSettingsRepository _repository;
  final Future<bool> Function()? _isDeepWikiAvailable;
  final Future<bool> Function(String toolName)? _isDynamicToolAvailable;

  Future<ToolExecutionMode> getExecutionMode() async {
    final storedName = await _repository.getToolExecutionModeName();
    if (storedName == null) {
      return ToolExecutionMode.balanced;
    }

    final matched = ToolExecutionMode.values.where(
      (value) => value.name == storedName,
    );
    if (matched.isEmpty) {
      return ToolExecutionMode.balanced;
    }

    return matched.first;
  }

  Future<void> saveExecutionMode(ToolExecutionMode mode) {
    return _repository.saveToolExecutionModeName(mode.name);
  }

  /// Resolves exposure and execution against the owning turn's persisted events.
  Future<ToolAccessSnapshot> resolveToolAccess(
    ToolDefinition tool, {
    List<ChatEvent> currentTurnEvents = const [],
  }) async {
    final skillId = tool.requiredPreinstalledSkillId;
    if (skillId != null &&
        (!const SkillInvocationGuard()
                .hasPreinstalledActivation(currentTurnEvents, skillId) ||
            (await _repository.getDisabledSkillIds()).contains(skillId))) {
      return _buildToolAccess(tool, ToolPolicyDecision.blocked);
    }
    if (tool.name == 'generate_image' &&
        !await _hasImageGenerationRuntimeConfig()) {
      Logger.i(
        _tag,
        'resolveToolAccess tool=${tool.name} decision=blocked source=image_generation_not_configured',
      );
      return _buildToolAccess(
        tool,
        ToolPolicyDecision.blocked,
      );
    }

    final blockedTools = await _repository.getBlockedToolNames();
    // Hiding either half of the application contract leaves no usable pair.
    final blockedDependency = switch (tool.name) {
      'image_search' => blockedTools.contains('web_search'),
      'create_application' =>
        blockedTools.contains('create_application__guideline'),
      'create_application__guideline' =>
        blockedTools.contains('create_application'),
      'inspect_application' =>
        blockedTools.contains('create_application') ||
            blockedTools.contains('create_application__guideline'),
      _ => false,
    };
    if (blockedTools.contains(tool.name) || blockedDependency) {
      Logger.i(
        _tag,
        'resolveToolAccess tool=${tool.name} decision=blocked source=blocked_list',
      );
      return _buildToolAccess(
        tool,
        ToolPolicyDecision.blocked,
      );
    }
    if (tool.name == DeepWikiStructureToolHandler.name &&
        await _isDeepWikiAvailable?.call() != true) {
      return _buildToolAccess(tool, ToolPolicyDecision.blocked);
    }
    if (_isDynamicToolAvailable != null &&
        tool.name.startsWith('mcp__') &&
        await _isDynamicToolAvailable!(tool.name) != true) {
      return _buildToolAccess(tool, ToolPolicyDecision.blocked);
    }

    // Image discovery requires a configured image-capable search provider
    // (such as Tavily or Wikimedia Commons), independent of image generation.
    if (tool.name == 'image_search') {
      final config = await _repository.getAdditionalConfig();
      final resolved = const WebSearchConfigResolver().resolve(config);
      if (!resolved.hasConfiguredImageSearch) {
        Logger.i(_tag,
            'resolveToolAccess tool=image_search decision=blocked source=search_not_configured');
        return _buildToolAccess(tool, ToolPolicyDecision.blocked);
      }
    }
    if (tool.requiresExplicitApproval) {
      return _buildToolAccess(tool, ToolPolicyDecision.requireConfirmation);
    }
    // Phone control tools enforce their own native per-action safety gate and
    // overlay confirmation card on Android, so Flutter chat-card confirmation
    // would double-prompt while another app is in the foreground. Blocked
    // tools and explicit per-call approvals above remain strictly enforced.
    if (tool.name.startsWith('phone_')) {
      return _buildToolAccess(tool, ToolPolicyDecision.autoRun);
    }
    final trustedTools = await _repository.getTrustedToolNames();
    if (trustedTools.contains(tool.name)) {
      Logger.i(
        _tag,
        'resolveToolAccess tool=${tool.name} decision=autoRun source=trusted_list',
      );
      return _buildToolAccess(
        tool,
        ToolPolicyDecision.autoRun,
      );
    }

    final mode = await getExecutionMode();
    final executionDecision = switch (mode) {
      ToolExecutionMode.conservative => _allowsAutoRunInConservativeMode(tool)
          ? ToolPolicyDecision.autoRun
          : ToolPolicyDecision.requireConfirmation,
      ToolExecutionMode.balanced => tool.requiresConfirmation
          ? ToolPolicyDecision.requireConfirmation
          : ToolPolicyDecision.autoRun,
      ToolExecutionMode.aggressive => ToolPolicyDecision.autoRun,
    };
    return _buildToolAccess(tool, executionDecision);
  }

  bool _allowsAutoRunInConservativeMode(ToolDefinition tool) {
    if (tool.requiresConfirmation) {
      return false;
    }
    if (tool.runtimeKind == ToolRuntimeKind.userInteraction) {
      return true;
    }
    if (tool.isConcurrencySafe) {
      return true;
    }
    // First-party skill actions that do not declare confirmation (such as
    // create_personal_task) were already gated by turn-level skill activation.
    if (tool.requiredPreinstalledSkillId != null) {
      return true;
    }
    return false;
  }

  Future<ToolPolicyDecision> resolveExecutionMode(ToolDefinition tool) async {
    return (await resolveToolAccess(tool)).executionDecision;
  }

  Future<void> trustTool(String toolName) {
    return _repository.addTrustedToolName(toolName);
  }

  Future<void> untrustTool(String toolName) {
    return _repository.removeTrustedToolName(toolName);
  }

  Future<Set<String>> getBlockedToolNames() {
    return _repository.getBlockedToolNames();
  }

  Future<void> blockTool(String toolName) {
    return _repository.addBlockedToolName(toolName);
  }

  Future<void> unblockTool(String toolName) {
    return _repository.removeBlockedToolName(toolName);
  }

  ToolAccessSnapshot _buildToolAccess(
    ToolDefinition tool,
    ToolPolicyDecision executionDecision,
  ) {
    return ToolAccessSnapshot.fromDecision(
      definition: tool,
      executionDecision: executionDecision,
    );
  }

  Future<bool> _hasImageGenerationRuntimeConfig() async {
    final providers = await _repository.getProviders();
    final additionalConfig = await _repository.getAdditionalConfig();
    return const ImageGenerationConfigResolver().resolve(
          providers: providers,
          additionalConfig: additionalConfig,
        ) !=
        null;
  }
}
