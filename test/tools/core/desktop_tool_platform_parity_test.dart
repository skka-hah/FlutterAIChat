import 'dart:io';

import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/skills/skill_runtime_service.dart';
import 'package:ai_chat/services/skills/skill_storage_service.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/tools/default_tool_runtime_registry.dart';
import 'package:ai_chat/tools/handlers/submit_model_recommendation_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../testing/testing.dart';

void main() {
  test('desktop platforms receive core cross-platform tools', () async {
    final tempDir =
        await Directory.systemTemp.createTemp('desktop-tool-parity-');
    addTearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });
    SharedPreferences.setMockInitialValues({});
    final settingsRepository = AppSettingsRepository(
      await SharedPreferences.getInstance(),
      localDefaultsLoader: () async => null,
    );
    final skillRuntimeService = SkillRuntimeService(
      storageService: SkillStorageService(
        rootDirectoryProvider: () async => tempDir,
      ),
      settingsRepository: settingsRepository,
    );
    final registry = buildDefaultToolRuntimeRegistry(
      toolExecutor: ToolExecutor(chatStorage: FakeChatStorage()),
      skillRuntimeService: skillRuntimeService,
      appSettingsRepository: settingsRepository,
    );

    const expectedRegistryTools = [
      'skill',
      'search_chat_history',
      'generate_image',
      'image_search',
    ];
    for (final platform in ['macos', 'windows', 'linux', 'web']) {
      final names = registry
          .getDefinitionsForPlatform(platform)
          .map((definition) => definition.name)
          .toSet();
      expect(
        names,
        containsAll(expectedRegistryTools),
        reason: 'platform=$platform',
      );
    }

    final submitDefinition = SubmitModelRecommendationToolHandler(
      submit: (_) => const ToolResult(
        toolName: SubmitModelRecommendationToolHandler.toolName,
        status: ToolExecutionStatus.success,
      ),
    ).definition;
    expect(
      submitDefinition.supportedPlatforms,
      containsAll(['android', 'ios', 'web', 'macos', 'windows', 'linux']),
    );
  });
}
