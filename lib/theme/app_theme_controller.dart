import 'package:ai_chat/providers/chat_dependency_providers.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app_theme_spec.dart';
import 'app_ui_font_option.dart';

final appThemeControllerProvider =
    NotifierProvider<AppThemeController, AppThemeSpec>(AppThemeController.new);

class AppThemeController extends Notifier<AppThemeSpec> {
  bool _didScheduleRestore = false;
  bool _hasExplicitTheme = false;
  bool _hasExplicitFont = false;

  AppSettingsRepository? get _repository {
    try {
      return ref.read(appSettingsRepositoryProvider);
    } on UnimplementedError {
      return null;
    }
  }

  @override
  AppThemeSpec build() {
    if (!_didScheduleRestore) {
      _didScheduleRestore = true;
      Future<void>.microtask(_restorePersistedAppearance);
    }
    return AppThemeSpec.claude();
  }

  Future<void> _restorePersistedAppearance() async {
    final repository = _repository;
    if (repository == null) {
      return;
    }
    final storedThemeId = await repository.getThemeId();
    final storedFontId = await repository.getUiFontId();
    var next = state;
    if (!_hasExplicitTheme && storedThemeId != null) {
      final resolvedTheme = AppThemeSpec.resolveById(storedThemeId);
      if (resolvedTheme != null) {
        next = resolvedTheme.withUiFontFamily(next.core.typography.uiFontFamily);
      }
    }
    if (!_hasExplicitFont && storedFontId != null) {
      final resolvedFont = AppUiFontOption.resolveById(storedFontId);
      if (resolvedFont != null) {
        next = next.withUiFontFamily(resolvedFont.fontFamily);
      }
    }
    if (!identical(next, state)) {
      state = next;
    }
  }

  Future<void> setTheme(String id) async {
    final nextTheme = AppThemeSpec.resolveById(id);
    if (nextTheme == null) {
      return;
    }
    _hasExplicitTheme = true;
    state = nextTheme.withUiFontFamily(state.core.typography.uiFontFamily);
    final repository = _repository;
    if (repository == null) {
      return;
    }
    await repository.saveThemeId(nextTheme.id);
  }

  Future<void> setUiFont(String id) async {
    final nextFont = AppUiFontOption.resolveById(id);
    if (nextFont == null) {
      return;
    }
    _hasExplicitFont = true;
    state = state.withUiFontFamily(nextFont.fontFamily);
    final repository = _repository;
    if (repository == null) {
      return;
    }
    await repository.saveUiFontId(nextFont.id);
  }
}
