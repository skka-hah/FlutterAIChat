import 'package:ai_chat/providers/chat_dependency_providers.dart';
import 'package:ai_chat/providers/memory_providers.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/memory/memory_store.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/widgets/settings/memory_settings_sheet.dart';
import 'package:ai_chat/widgets/shared/app_compact_switch.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _EmptyStore extends Fake implements MemoryStore {
  @override
  Future<List<MemoryTopic>> list() async => [];
}

void main() {
  for (final spec in AppThemeSpec.builtInThemes()) {
    testWidgets('memory controls remain independent on ${spec.id}',
        (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final repository = AppSettingsRepository(prefs);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          appSettingsRepositoryProvider.overrideWithValue(repository),
          memoryStoreProvider.overrideWithValue(_EmptyStore()),
        ],
        child: MaterialApp(
          theme: AppTheme.fromSpec(spec),
          home: const Scaffold(body: SafeArea(child: MemorySettingsRow())),
        ),
      ));
      expect(find.text('手动管理'), findsOneWidget);
      await tester.tap(find.text('长期记忆'));
      await tester.pumpAndSettle();
      expect(find.textContaining('辅助模型'), findsOneWidget);
      expect(find.byType(AppCompactSwitch), findsNWidgets(2));
      await tester.tap(find.byType(AppCompactSwitch).last);
      await tester.pumpAndSettle();
      expect(repository.saveMemoryAutomatically, isTrue);
      expect(repository.useSavedMemory, isFalse);
      expect(tester.takeException(), isNull);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(find.text('仅整理'), findsOneWidget);
    });
  }
}
