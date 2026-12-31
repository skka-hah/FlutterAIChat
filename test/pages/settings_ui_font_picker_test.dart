import 'package:ai_chat/models/skill/skill_descriptor.dart';
import 'package:ai_chat/pages/settings_page.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/skills/skill_runtime_service.dart';
import 'package:ai_chat/services/skills/skill_storage_service.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/theme/app_theme_controller.dart';
import 'package:ai_chat/theme/app_typography.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 120));
  }
}

class _EmptySkillRuntimeService extends SkillRuntimeService {
  _EmptySkillRuntimeService()
      : super(
          storageService: SkillStorageService(
            rootDirectoryProvider: () async =>
                throw UnimplementedError('not used in test'),
          ),
        );

  @override
  Future<List<SkillDescriptor>> listInstalledSkills() async =>
      const <SkillDescriptor>[];
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets(
      'settings page switches and persists UI font with live preview options',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(430, 932));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final preferences = await SharedPreferences.getInstance();
    final repository = AppSettingsRepository(preferences);
    String? observedUiFont;
    String? observedDocFont;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appSettingsRepositoryProvider.overrideWithValue(repository),
          sharedPreferencesProvider.overrideWithValue(preferences),
          skillRuntimeServiceProvider
              .overrideWithValue(_EmptySkillRuntimeService()),
        ],
        child: Consumer(
          builder: (context, ref, _) {
            final activeTheme = ref.watch(appThemeControllerProvider);
            return MaterialApp(
              theme: AppTheme.fromSpec(activeTheme),
              themeAnimationDuration: Duration.zero,
              home: Builder(
                builder: (innerContext) {
                  observedUiFont =
                      AppTypography.resolveUiFontFamily(innerContext);
                  observedDocFont =
                      AppTypography.resolveDocumentFontFamily(innerContext);
                  return const SettingsPage();
                },
              ),
            );
          },
        ),
      ),
    );
    await _settle(tester);

    final fontRow = find.byKey(const ValueKey('settings-ui-font-row'));
    await tester.ensureVisible(fontRow);
    await _settle(tester);
    expect(fontRow, findsOneWidget);
    expect(
      find.descendant(of: fontRow, matching: find.text('默认')),
      findsOneWidget,
    );
    expect(observedUiFont, 'AnthropicSans');
    expect(observedDocFont, 'AnthropicSans');

    await tester.tap(fontRow);
    await _settle(tester);

    expect(find.byKey(const ValueKey('ui-font-picker-sheet')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('ui-font-option-aichat-sans-hybrid')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('ui-font-option-aichat-sans-manrope')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('ui-font-option-aichat-sans-bricolage')),
      findsOneWidget,
    );

    await tester
        .tap(find.byKey(const ValueKey('ui-font-option-aichat-sans-hybrid')));
    await _settle(tester);

    expect(find.byKey(const ValueKey('ui-font-picker-sheet')), findsNothing);
    expect(
      find.descendant(of: fontRow, matching: find.text('混编高定')),
      findsOneWidget,
    );
    expect(await repository.getUiFontId(), 'aichat-sans-hybrid');
    expect(observedUiFont, 'AIChatSansHybrid');
    expect(observedDocFont, 'AIChatSansHybrid');
    expect(tester.takeException(), isNull);
  });
}
