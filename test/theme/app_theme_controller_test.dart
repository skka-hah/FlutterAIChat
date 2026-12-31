import 'package:ai_chat/providers/chat_dependency_providers.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/theme/app_theme_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('defaults to Claude theme and persists selected theme id', () async {
    final preferences = await SharedPreferences.getInstance();
    final repository = AppSettingsRepository(preferences);
    final container = ProviderContainer(
      overrides: [
        appSettingsRepositoryProvider.overrideWithValue(repository),
      ],
    );
    addTearDown(container.dispose);

    expect(container.read(appThemeControllerProvider).id, 'claude');

    await container.read(appThemeControllerProvider.notifier).setTheme('olive-paper');

    expect(await repository.getThemeId(), 'olive-paper');
    expect(container.read(appThemeControllerProvider).id, 'olive-paper');
  });

  test('restores persisted theme once without re-triggering build loop', () async {
    SharedPreferences.setMockInitialValues({
      'appearance.theme_id': 'olive-paper',
    });
    final preferences = await SharedPreferences.getInstance();
    final repository = AppSettingsRepository(preferences);
    final container = ProviderContainer(
      overrides: [
        appSettingsRepositoryProvider.overrideWithValue(repository),
      ],
    );
    addTearDown(container.dispose);

    expect(container.read(appThemeControllerProvider).id, 'claude');

    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    expect(container.read(appThemeControllerProvider).id, 'olive-paper');
  });

  test('persists selected UI font and preserves it across theme changes',
      () async {
    final preferences = await SharedPreferences.getInstance();
    final repository = AppSettingsRepository(preferences);
    final container = ProviderContainer(
      overrides: [
        appSettingsRepositoryProvider.overrideWithValue(repository),
      ],
    );
    addTearDown(container.dispose);

    expect(
      container.read(appThemeControllerProvider).core.typography.uiFontFamily,
      'AnthropicSans',
    );

    await container
        .read(appThemeControllerProvider.notifier)
        .setUiFont('aichat-sans-hybrid');

    expect(await repository.getUiFontId(), 'aichat-sans-hybrid');
    expect(
      container.read(appThemeControllerProvider).core.typography.uiFontFamily,
      'AIChatSansHybrid',
    );
    expect(
      container
          .read(appThemeControllerProvider)
          .core
          .typography
          .documentFontFamily,
      'AIChatSansHybrid',
    );

    await container
        .read(appThemeControllerProvider.notifier)
        .setTheme('olive-paper');

    expect(container.read(appThemeControllerProvider).id, 'olive-paper');
    expect(
      container.read(appThemeControllerProvider).core.typography.uiFontFamily,
      'AIChatSansHybrid',
    );
  });

  test('restores persisted theme and UI font together', () async {
    SharedPreferences.setMockInitialValues({
      'appearance.theme_id': 'olive-paper',
      'appearance.ui_font_id': 'aichat-sans-bricolage',
    });
    final preferences = await SharedPreferences.getInstance();
    final repository = AppSettingsRepository(preferences);
    final container = ProviderContainer(
      overrides: [
        appSettingsRepositoryProvider.overrideWithValue(repository),
      ],
    );
    addTearDown(container.dispose);

    container.read(appThemeControllerProvider);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    final restored = container.read(appThemeControllerProvider);
    expect(restored.id, 'olive-paper');
    expect(restored.core.typography.uiFontFamily, 'AIChatSansBricolage');
  });
}
